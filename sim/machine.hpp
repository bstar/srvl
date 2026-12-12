// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "Vsrvl_soc.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

class Console {
public:
    static constexpr unsigned width=320, height=204, clocks_per_frame=400*262;
    static constexpr unsigned clock_hz=clocks_per_frame*60;
    // Where the game's screen tables are on this machine.
    static constexpr unsigned tiles_base=0x2000, hud_base=0x3000, sprites_base=0x4100;
    static constexpr const char* name="prototype";
    VerilatedContext context;
    Vsrvl_soc model{&context};
    std::array<uint32_t,width*height> pixels{};
    std::array<uint8_t,65536> writes{}; // Bus observation only, never feeds the CPU.
    std::vector<int16_t> audio;
    uint64_t clocks=0, opcode_fetches=0, bus_writes=0, sleeps=0;
    std::array<unsigned,4> note_ons{}; // gate-on writes to each sound voice
    unsigned audio_divider=0;

    Console() { reset(); }
    void tick() {
        model.clk=0; model.eval();
        if (model.trace_write) {
            writes[model.trace_address]=model.trace_data;
            if (model.trace_address==0x4027 && (model.trace_data&1)) ++sleeps;
            if (model.trace_address>=0x4300 && model.trace_address<0x4320 && (model.trace_address&7)==3 && (model.trace_data&1))
                ++note_ons[(model.trace_address>>3)&3];
            ++bus_writes;
        }
        if (model.trace_sync) ++opcode_fetches;
        model.clk=1; model.eval();
        if (model.de && model.video_x<width && model.video_y<height)
            pixels[model.video_y*width+model.video_x]=0xff000000u | (uint32_t(model.red)<<16)
                | (uint32_t(model.green)<<8) | uint32_t(model.blue);
        if (++audio_divider==131) { // 6.288 MHz / 131 = 48 kHz, exactly 800 stereo samples/frame.
            audio_divider=0;
            audio.push_back(int16_t(model.audio_left));
            audio.push_back(int16_t(model.audio_right));
        }
        ++clocks;
    }
    void reset() {
        model.reset=1; model.buttons=0;
        for (int i=0;i<8;++i) tick();
        model.reset=0;
        pixels.fill(0xff000000u); writes.fill(0);
        audio.clear(); audio_divider=0;
    }
    void frame(uint8_t buttons=0) {
        audio.clear(); model.buttons=buttons;
        const auto old=model.frame_count;
        unsigned count=0;
        do {
            tick();
            if (++count>clocks_per_frame+8) throw std::runtime_error("Video frame timeout");
        } while(model.frame_count==old);
    }
    uint8_t diagnostic() const { return model.diagnostic; }
    // Per-frame checks that depend on this machine's sound hardware.
    void check_frame() const {
        if (audio.size()!=1600) throw std::runtime_error("Expected 800 stereo sample pairs per video frame");
        // Four voices, each +/- volume*128: the mix is a multiple of 128 within
        // +/-7680. The game leaves every voice centered, so both sides match.
        for (unsigned i=0;i<audio.size();i+=2) {
            if (audio[i]%128 || audio[i]>7680 || audio[i]<-7680) throw std::runtime_error("Sound mix is outside the four voices' range");
            if (audio[i]!=audio[i+1]) throw std::runtime_error("Centered voices produced different stereo sides");
        }
        for (unsigned v=0;v<4;++v)
            if (writes[0x4304+8*v]) throw std::runtime_error("ROM moved a voice off center");
    }
    // The game keeps its test-visible state at fixed zero-page addresses and
    // the current maze at $0200; see firmware/courier.s.
    unsigned word(unsigned lo,unsigned hi) const { return writes[lo] | (unsigned(writes[hi])<<8); }
    unsigned actor_x(unsigned i) const { return word(0x0a+i,0x15+i); }
    unsigned actor_y(unsigned i) const { return word(0x20+i,0x2b+i); }
    unsigned player_x() const { return actor_x(0); }
    unsigned player_y() const { return actor_y(0); }
    unsigned enemy_x(unsigned i=0) const { return actor_x(i+1); }
    unsigned enemy_y(unsigned i=0) const { return actor_y(i+1); }
    unsigned enemies() const { return writes[0x03]; }
    bool jammed() const { return writes[0x04]!=0; }
    unsigned cam_x() const { return word(0x06,0x07); }
    unsigned cam_y() const { return word(0x08,0x09); }
    unsigned layout_c(unsigned i) const { return writes[0x36+i]; }
    unsigned layout_r(unsigned i) const { return writes[0x3d+i]; }
    unsigned deadline() const { return writes[0x44] | (unsigned(writes[0x45])<<8) | (unsigned(writes[0x46])<<16); }
    unsigned music_track() const { return writes[0x47]; } // $ff only before the first frame
    bool hurry() const { return writes[0x48]!=0; }
    uint8_t mask(unsigned col,unsigned row) const { return writes[0x0200+(row>>3)*256+(row&7)*32+col]; }
    uint8_t hud(unsigned row,unsigned col) const { return writes[hud_base+row*64+col]; }
    unsigned score() const { return (model.diagnostic>>4)&7; }
    unsigned state() const { return model.diagnostic&3; }
    unsigned level() const { return writes[0x02]; }
    void report(std::ostream&) const {}
    void screenshot(const std::string& path) const {
        std::ofstream file(path,std::ios::binary);
        if (!file) throw std::runtime_error("Cannot write screenshot: "+path);
        file<<"P6\n"<<width<<" "<<height<<"\n255\n";
        for (auto pixel:pixels) {
            const char rgb[]={char(pixel>>16),char(pixel>>8),char(pixel)};
            file.write(rgb,3);
        }
    }
};
