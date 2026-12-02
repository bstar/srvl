// SPDX-License-Identifier: GPL-2.0-or-later
// Circuit Courier on the enhanced system, behind the interface the prototype's
// Console offers, so the same simulator front end and self-test drive it.
//
// Test infrastructure only. This supplies clocks and the independent SDRAM pin
// model and draws nothing for the system under test. Every transport frame is
// compared with a separately written statement of the prototype's display
// rule (tiles, attributes, eight sprites, sixteen colors), applied to the
// game's own tables as they stood when the frame was swapped in. Those tables
// are read from the CPU's bus writes and from the bitmap files the prototype
// uses; nothing is read back from the enhanced video hardware.
#pragma once
#include "Venhanced_system.h"
#include "verilated.h"
#include "audio-model.hpp"
#include "i2s-decoder.hpp"
#include "sdram-model.hpp"
#include <algorithm>
#include <array>
#include <cstdint>
#include <deque>
#include <fstream>
#include <ostream>
#include <stdexcept>
#include <string>
#include <vector>

#ifndef COURIER_FONT_FILE
#define COURIER_FONT_FILE "font.hex"
#endif
#ifndef COURIER_SPRITE_FILE
#define COURIER_SPRITE_FILE "sprites.hex"
#endif

class Console {
public:
    static constexpr unsigned width=320, height=204;
    // Where the game keeps its screen tables on this machine. Independent
    // literals: they are checked against the ROM by the pixel comparison.
    static constexpr unsigned tiles_base=0x1000, attributes_base=0x1800, sprites_base=0x0240, palette_base=0x0200;
    static constexpr const char* name="enhanced";
    VerilatedContext context;
    Venhanced_system model{&context};
    SdramModel memory;
    std::array<uint32_t,width*height> pixels{};
    std::array<uint8_t,65536> writes{}; // Bus observation only, never feeds the CPU.
    std::vector<int16_t> audio;
    uint64_t clocks=0, opcode_fetches=0, bus_writes=0;

    // What one transport frame cost. Times are system clocks (64 MHz) counted
    // from the swap that started the frame's work.
    struct Load {
        uint64_t frames=0, black=0, swaps=0, missed=0, late_frames=0, late_writes=0, mismatched=0;
        uint64_t cells_done_max=0, request_max=0, request_sum=0, requests=0;
        uint64_t fetches_max=0, cell_writes_max=0, commands_max=0;
        std::array<uint64_t,18> request_ms{};     // histogram of swap-to-request time, 1 ms bins
    } load;

    Console() {
        font=read_hex(COURIER_FONT_FILE,2048);
        sprite_rows=read_hex(COURIER_SPRITE_FILE,128);
        model.clk=0;model.memory_clk=0;model.video_clk=0;model.audio_clk=0;model.buttons=0;model.dq_in=0;
        reset();
    }
    void reset() {
        model.reset=1;model.video_reset=1;model.audio_reset=1;model.eval();
        memory.expect_initialization();
        const uint64_t until=clocks+64;
        while(clocks<until) step();
        model.reset=0;model.video_reset=0;model.audio_reset=0;
        pixels.fill(0xff000000u);writes.fill(0);audio.clear();
        captured=0;frame_ready=false;shown=false;previous_bank=model.display_bank;
        filter=AudioModel{};decoder.reset();snapshots.clear();sent.clear();
        snapshot=Tables{};have_snapshot=false;since_swap=0;requested=false;cells_marked=false;
        frame_fetches=frame_cell_writes=frame_commands=frame_late=0;since_reset=0;bad_mix=false;
    }
    void frame(uint8_t buttons=0) {
        audio.clear();model.buttons=buttons;
        frame_ready=false;
        const uint64_t deadline=clocks+3000000;
        while(!frame_ready && clocks<deadline) step();
        if(!frame_ready) throw std::runtime_error("Video frame timeout");
        finish_frame();
    }
    uint8_t diagnostic() const { return model.diagnostic; }
    // Per-frame checks that depend on this machine's sound hardware.
    void check_frame() const {
        if(model.diagnostic==0xef) throw std::runtime_error("Game stopped itself: video underrun, ownership fault, audio underrun or a rejected command");
        // The serial transmitter starts a little after reset.
        if((since_reset>2 && audio.size()<1596) || audio.size()>1604) throw std::runtime_error("Expected about 800 stereo sample pairs per video frame, got "+std::to_string(audio.size()/2));
        if(bad_mix) throw std::runtime_error("Voice amplitude is outside the range the ROM programs");
        const uint8_t volume=writes[0x4612];
        if((volume>>4)!=(volume&15)) throw std::runtime_error("ROM did not set the voice to the same level on both sides");
    }
    unsigned player_x() const { return sprite_x(0); }
    unsigned player_y() const { return writes[sprites_base+2]; }
    unsigned enemy_x(unsigned i=0) const { return sprite_x(2+i); }
    unsigned enemy_y(unsigned i=0) const { return writes[sprites_base+16+i*8+2]; }
    unsigned enemies() const { const auto n=writes[tiles_base+10];return n>='2' && n<='5'?n-'0':0; }
    bool jammed() const { return writes[sprites_base+16+4]==11; }
    unsigned score() const { return (model.diagnostic>>4)&3; }
    unsigned state() const { return model.diagnostic&3; }
    unsigned level() const { return writes[tiles_base+4*40+31]-'1'; }
    // The measured load, as text and as the fields of a JSON object.
    void report(std::ostream& out,bool json=false) const {
        const auto ms=[](uint64_t clocks) { return double(clocks)/64000.0; };
        if(json) {
            out<<"\"frames\":"<<load.frames<<",\"black_frames_before_display\":"<<load.black<<",\"swaps\":"<<load.swaps
               <<",\"frames_without_a_swap\":"<<load.missed<<",\"frames_with_late_writes\":"<<load.late_frames
               <<",\"late_writes\":"<<load.late_writes<<",\"frames_differing_from_prototype_rule\":"<<load.mismatched
               <<",\"post_swap_work_max_ms\":"<<ms(load.cells_done_max)<<",\"swap_to_request_max_ms\":"<<ms(load.request_max)
               <<",\"swap_to_request_mean_ms\":"<<(load.requests ? ms(load.request_sum)/double(load.requests):0)
               <<",\"opcode_fetches_max_per_frame\":"<<load.fetches_max<<",\"map_entry_writes_max_per_frame\":"<<load.cell_writes_max
               <<",\"graphics_commands_max_per_frame\":"<<load.commands_max<<",\"swap_to_request_histogram_ms\":[";
            for(size_t i=0;i<load.request_ms.size();++i) out<<(i?",":"")<<load.request_ms[i];
            out<<"]";
            return;
        }
        out<<"Load: "<<load.frames<<" frames, "<<load.black<<" black before the display came on, "<<load.swaps<<" swaps, "
           <<load.missed<<" frames without a swap, "<<load.late_frames<<" frames with late tile or color writes ("<<load.late_writes
           <<" writes), "<<load.mismatched<<" frames differing from the prototype rule\n"
           <<"      work after a swap done by "<<ms(load.cells_done_max)<<" ms at most; next swap requested "
           <<(load.requests ? ms(load.request_sum)/double(load.requests):0)<<" ms after the last on average, "<<ms(load.request_max)<<" ms at most\n"
           <<"      per frame at most "<<load.fetches_max<<" opcode fetches, "<<load.cell_writes_max<<" map entries, "<<load.commands_max<<" graphics commands\n"
           <<"      swap-to-request histogram, 1 ms bins:";
        for(auto n:load.request_ms) out<<" "<<n;
        out<<"\n";
    }
    void screenshot(const std::string& path) const {
        std::ofstream file(path,std::ios::binary);
        if (!file) throw std::runtime_error("Cannot write screenshot: "+path);
        file<<"P6\n"<<width<<" "<<height<<"\n255\n";
        for (auto pixel:pixels) {
            const char rgb[]={char(pixel>>16),char(pixel>>8),char(pixel)};
            file.write(rgb,3);
        }
    }

private:
    // Time unit: half a picosecond. 64 MHz, 25.2 MHz and 12.288 MHz with
    // unrelated phase; the CPU clock is the system clock divided by eight.
    static constexpr uint64_t system_half=15625, video_half=39683, audio_half=81380;
    static constexpr unsigned cpu_divide=8;
    uint64_t next_system=0, next_video=7001, next_audio=4321;
    std::vector<uint16_t> capture=std::vector<uint16_t>(640*480);
    uint64_t captured=0;
    bool frame_ready=false, shown=false, previous_bank=false, previous_memory_clk=false, bad_mix=false;
    AudioModel filter;
    I2sDecoder decoder;
    std::deque<AudioModel::Pair> snapshots, sent;
    std::vector<unsigned> font, sprite_rows;

    struct Tables {
        std::array<uint8_t,1040> tiles{}, attributes{};
        std::array<uint8_t,64> sprites{};
        std::array<uint8_t,32> palette{};
    } snapshot;
    bool have_snapshot=false, requested=false, cells_marked=false;
    uint64_t since_swap=0, frame_fetches=0, frame_cell_writes=0, frame_commands=0, frame_late=0;
    bool frame_swapped=false;
    unsigned since_reset=0;

    static void require(bool ok,const char* why) { if(!ok) throw std::runtime_error(why); }
    static std::vector<unsigned> read_hex(const std::string& path,size_t count) {
        std::ifstream file(path);
        if(!file) throw std::runtime_error("Cannot read "+path);
        std::vector<unsigned> values;
        std::string word;
        while(file>>word) values.push_back(unsigned(std::stoul(word,nullptr,16)));
        if(values.size()!=count) throw std::runtime_error("Unexpected size: "+path);
        return values;
    }
    unsigned sprite_x(unsigned slot) const { return writes[sprites_base+slot*8] | ((writes[sprites_base+slot*8+1]&1u)<<8); }

    // The prototype's display rule, restated from its description: a cell is
    // glyph ink in the attribute's high color over paper in its low color;
    // sprite ink 1 is color 1, ink 2 the sprite's body color, ink 3 color 15;
    // the lowest enabled slot covering a pixel wins.
    uint32_t expected_pixel(const Tables& t,unsigned x,unsigned y) const {
        const unsigned cell=(y/8)*40+x/8;
        const unsigned attribute=t.attributes[cell];
        unsigned color=(font[t.tiles[cell]*8u+y%8]>>(7-x%8))&1 ? attribute>>4:attribute&15;
        for(unsigned slot=0;slot<8;++slot) {
            const uint8_t* s=&t.sprites[slot*8];
            if(!(s[5]&1)) continue;
            int lx=int(x)-int(s[0]|((s[1]&1)<<8)), ly=int(y)-int(s[2]);
            if(lx<0 || lx>15 || ly<0 || ly>15) continue;
            if(s[5]&2) lx=15-lx;
            if(s[5]&4) ly=15-ly;
            const unsigned ink=(sprite_rows[(s[3]&7)*16u+unsigned(ly)]>>(lx*2))&3;
            if(!ink) continue;
            color=ink==1 ? 1:ink==2 ? s[4]&15u:15;
            break;
        }
        const unsigned rgb=t.palette[color*2]|((t.palette[color*2+1]&15u)<<8);
        return 0xff000000u|(((rgb>>8)&15)*0x110000u)|(((rgb>>4)&15)*0x1100u)|((rgb&15)*0x11u);
    }
    void take_snapshot() {
        std::copy_n(&writes[tiles_base],1040,snapshot.tiles.begin());
        std::copy_n(&writes[attributes_base],1040,snapshot.attributes.begin());
        std::copy_n(&writes[sprites_base],64,snapshot.sprites.begin());
        std::copy_n(&writes[palette_base],32,snapshot.palette.begin());
        have_snapshot=true;
    }

    void cpu_edge() {
        if(model.trace_sync) { ++opcode_fetches;++frame_fetches; }
        if(!model.trace_write) return;
        const unsigned address=model.trace_address, data=model.trace_data;
        writes[address]=uint8_t(data);++bus_writes;
        if(address==0x4403 && (data&1)) ++frame_commands;
        // A map entry is stored by the write to the second data byte. It is
        // late if scanout may already have fetched a line of the tile row it
        // changes: that row can then show old and new. Scanout fetches a
        // canvas line two output lines before showing it and the first two
        // six lines before the canvas; this allows two lines more.
        if(address==0x4513 && (writes[0x4511]&0x10)) {
            ++frame_cell_writes;
            const unsigned row=((unsigned(writes[0x4511])<<8|writes[0x4510])&0x7ff)/64;
            if(shown && model.video_y<480 && model.video_y+(row ? 4u:8u)>=36+row*16) ++frame_late;
        }
        if(address>=0x4505 && address<=0x4506 && shown && model.video_y<480 && model.video_y+4u>=36) ++frame_late;
        if(address==0x4501 && (data&2) && !requested) {
            requested=true;
            // Requests made while booting, before a picture is up, are not
            // part of the frame load.
            if(shown) {
            load.request_max=std::max(load.request_max,since_swap);load.request_sum+=since_swap;++load.requests;
            ++load.request_ms[std::min<uint64_t>(since_swap/64000,load.request_ms.size()-1)];
            }
        }
        // The frame counter is bumped when the work after a swap is finished.
        if(address==0x0284 && !cells_marked) { cells_marked=true;load.cells_done_max=std::max(load.cells_done_max,since_swap); }
    }
    void system_edge() {
        if(model.clk) {
            model.clk=0;model.dq_in=memory.dq();model.eval();
            memory.edge({bool(model.sdram_cke),bool(model.sdram_cs_n),bool(model.sdram_ras_n),bool(model.sdram_cas_n),bool(model.sdram_we_n),bool(model.dq_oe),
                         uint16_t(model.sdram_a),uint8_t(model.sdram_ba),uint8_t(model.sdram_dqm),uint32_t(model.dq_out)});
            model.dq_in=memory.dq();model.eval();
            return;
        }
        const bool memory_clk=(clocks%cpu_divide)<cpu_divide/2;
        // The CPU samples its bus on the falling edge; observe it just before.
        if(previous_memory_clk && !memory_clk && !model.reset) cpu_edge();
        previous_memory_clk=memory_clk;
        model.memory_clk=memory_clk;
        const AudioModel::Pair filtered=filter.output(model.audio_enable);
        const int left=int16_t(model.audio_left), right=int16_t(model.audio_right);
        filter.step(int16_t(left),int16_t(right),model.audio_enable,model.reset);
        model.clk=1;model.eval();++clocks;++since_swap;
        if(model.reset) return;
        if(model.audio_snapshot_valid) {
            const AudioModel::Pair taken{int16_t(model.audio_snapshot_left),int16_t(model.audio_snapshot_right)};
            require(taken==filtered,"sample handed to the transmitter differs from the independent filter model");
            snapshots.push_back(taken);
        }
        // One voice at level 6 of 15 on each side, and the same on both.
        if((left!=0 && left!=3072 && left!=-3072) || left!=right) bad_mix=true;
        require(!model.audio_underrun,"audio transmitter underrun");
        require(!model.protocol_fault,"memory/engine/scanout protocol fault");
        require(!model.ownership_fault,"graphics write into a surface owned by scanout");
        require(!model.underrun,"native scanout line underrun");
        if(bool(model.display_bank)!=previous_bank) {
            previous_bank=model.display_bank;
            take_snapshot();
            since_swap=0;requested=false;cells_marked=false;frame_swapped=true;++load.swaps;
        }
    }
    void video_edge() {
        model.video_clk=!model.video_clk;model.eval();
        if(!model.video_clk || model.video_reset) return;
        if(model.video_de) {
            require(model.video_x<640 && model.video_y<480,"active pixel outside the transport raster");
            capture[model.video_y*640u+model.video_x]=model.video_rgb;++captured;
            if(model.video_x==639 && model.video_y==479) {
                require(captured==640u*480u,"transport frame did not carry 640x480 active pixels");
                captured=0;frame_ready=true;
            }
        } else require(model.video_rgb==0,"color outside active video");
    }
    void audio_edge() {
        model.audio_clk=!model.audio_clk;model.eval();
        if(!model.audio_clk || model.audio_reset) return;
        if(model.audio_frame_strobe) {
            if(model.audio_frame_valid) { require(!snapshots.empty(),"transmitter sent a pair that was never handed over");sent.push_back(snapshots.front());snapshots.pop_front(); }
            else sent.emplace_back(0,0);
        }
        if(const auto pair=decoder.observe(model.audio_bclk,model.audio_ws,model.audio_sd)) {
            require(!sent.empty() && *pair==sent.front(),"decoded I2S pair differs from the pair handed to the transmitter");
            sent.pop_front();
            audio.push_back(pair->first);audio.push_back(pair->second);
        }
    }
    void step() {
        if(next_system<=next_video && next_system<=next_audio) { next_system+=system_half;system_edge(); }
        else if(next_video<=next_audio) { next_video+=video_half;video_edge(); }
        else { next_audio+=audio_half;audio_edge(); }
    }
    // The transport frame must be the canvas at exact 2x between black bars,
    // and the canvas must be what the prototype would show.
    void finish_frame() {
        bool any=false;
        for(unsigned y=0;y<480;++y) for(unsigned x=0;x<640;++x) {
            const uint16_t pixel=capture[y*640+x];
            any=any || pixel;
            if(y<36 || y>=444) require(pixel==0,"bar rows are not black");
            else {
                const unsigned at=((y-36)/2)*width+x/2;
                const uint32_t color=0xff000000u|(((pixel>>8)&15u)*0x110000u)|(((pixel>>4)&15u)*0x1100u)|((pixel&15u)*0x11u);
                if((x%2)==0 && ((y-36)%2)==0) pixels[at]=color;
                else require(pixels[at]==color,"canvas is not an exact 2x replication");
            }
        }
        ++load.frames;++since_reset;
        if(!any && !shown) ++load.black;
        else {
            shown=true;
            require(have_snapshot,"a picture was shown before any swap");
            unsigned wrong=0,first_x=0,first_y=0;
            for(unsigned y=0;y<height;++y) for(unsigned x=0;x<width;++x)
                if(pixels[y*width+x]!=expected_pixel(snapshot,x,y) && !wrong++) { first_x=x;first_y=y; }
            // A frame may differ from the prototype only when the CPU changed
            // a tile row or a color that the display had already reached.
            if(wrong) {
                ++load.mismatched;
                if(!frame_late) throw std::runtime_error("frame differs from the prototype display rule in "+std::to_string(wrong)+" pixels, first at "+std::to_string(first_x)+","+std::to_string(first_y)+" of frame "+std::to_string(load.frames)+", with no late tile or color write");
            }
            if(!frame_swapped) ++load.missed;
        }
        if(frame_late) { ++load.late_frames;load.late_writes+=frame_late; }
        load.fetches_max=std::max(load.fetches_max,frame_fetches);
        load.cell_writes_max=std::max(load.cell_writes_max,frame_cell_writes);
        load.commands_max=std::max(load.commands_max,frame_commands);
        frame_fetches=frame_cell_writes=frame_commands=frame_late=0;frame_swapped=false;
    }
};
