// SPDX-License-Identifier: GPL-2.0-or-later
// Fast model of the enhanced console, for playing and for quick checks: the
// R65C02 at 8 MHz with 16 KiB RAM and a 32 KiB ROM, and instruction-level
// models of the blocks at $4400 (blitter), $4500 (video control, tile planes,
// warp), $4600 (buttons, sound, stopwatches) and $4700 (cartridge). Each block
// follows its RTL in hardware/enhanced; the comments name what is simplified.
//
// Time. The CPU runs 8,000,000 cycles a second. A video frame is 525 lines of
// 800 pixel clocks at 25.2 MHz, 133,333 1/3 CPU cycles. The frame is presented
// at line 480; canvas row r is composed when the scanout fetches it, line 30
// for rows 0 and 1 and line 34 + 2r after that, from the tile memory, warp
// table and front surface as they are at that moment. A program that changes
// tile memory behind the beam shows the change a frame late, as on the board.
//
// Not modelled: clock-domain crossing delays (a few cycles), memory
// contention, the CPU's dummy reads, IRQs. Blitter commands finish after an
// estimated time (see blit_cost) and write their pixels when they finish.
#pragma once
#include "cpu65c02.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

struct Console {
  static constexpr double CPU_HZ=8000000.0;
  static constexpr double LINE=800.0*CPU_HZ/25200000.0;       // CPU cycles per output line
  static constexpr double FRAME=525.0*LINE;
  static constexpr unsigned WIDTH=320,HEIGHT=204;
  static constexpr uint32_t SURFACE0=0x100000,BANK_BIT=0x40000;
  static constexpr uint32_t CART_SDRAM=0x400000,CART_MAX=0x400000;

  std::array<uint8_t,16384> ram{};
  std::array<uint8_t,32768> rom{};
  std::vector<uint8_t> sdram=std::vector<uint8_t>(8u<<20,0);
  Cpu65C02<Console> cpu{*this};
  uint8_t buttons=0,diagnostic=0;
  std::function<void(uint8_t)> on_diagnostic;
  std::string fault;                 // first hardware rule the program broke

  // ---- video control ----
  bool enable=false,request=false,request_swap=false,request_planes=false;
  bool front=false,display_bank=false,warp_front=false,warp_bank=false;
  uint8_t frames=0,palette_index=0,palette_low=0;
  std::array<uint16_t,256> palette{};
  uint8_t staged_enable=0,held_enable=0,plane_enable=0;
  uint16_t staged_x[2]{},held_x[2]{},plane_x[2]{};
  uint8_t staged_y[2]{},held_y[2]{},plane_y[2]{};
  uint16_t tile_pointer=0;
  uint8_t tile_byte[3]{};
  std::array<uint32_t,2048> patterns{};
  std::array<uint16_t,4096> maps{};
  std::array<uint8_t,128> warp_parameters{};
  struct WarpEntry { bool valid=false,half=false; uint8_t u=0; uint16_t w=0; uint32_t texel=0; };
  std::array<WarpEntry,320> warp_table{};
  bool warp_on=false,warp_rows=false;

  // ---- frame timing and the picture ----
  uint64_t frame_index=0;            // frames presented
  double next_present=480*LINE;
  int next_row=-1;                   // the row the scanout fetches next, -1 before a present
  double row_time=0;
  bool frame_display=false,frame_bank=false;
  std::vector<uint16_t> building=std::vector<uint16_t>(WIDTH*HEIGHT),picture=std::vector<uint16_t>(WIDTH*HEIGHT);
  bool picture_ready=false;
  uint64_t pictures=0;

  // ---- blitter ----
  std::array<uint8_t,36> staging{},submitted{};
  bool busy=false,done=false,rejected=false,irq_enable=false;
  double busy_until=0;
  uint8_t result_error=0; uint16_t result_tag=0; uint32_t result_data=0;
  uint32_t counters[5]{};            // cycles, samples, pixels, reads, writes
  uint64_t blits=0; double blit_time=0;

  // ---- I/O ----
  bool audio_enable=false;
  uint8_t staged_step=0;
  struct Voice { uint16_t step=0; uint8_t volume=0; bool gate=false,noise=false; uint32_t phase=0; uint16_t shift=1; } voice[4];
  double audio_cycle=0,sample_rate=48000,sample_acc=0;
  std::vector<int16_t> audio;        // interleaved left, right
  bool timer_run[2]{}; uint32_t timer_count[2]{},timer_held[2]{}; uint64_t timer_divider[2]{};

  // ---- cartridge ----
  std::vector<uint8_t> cartridge_image;   // what the flash holds, header included
  bool cart_present=false; double cart_loaded_at=0; uint32_t cart_size=0,cart_offset=0;
  uint8_t cart_staging[2]{}; double cart_ready_at=0;

  explicit Console(const std::vector<uint8_t> &rom_image,const std::vector<uint8_t> &cart={}) {
    if(rom_image.size()!=rom.size()) throw std::runtime_error("the ROM must be 32 KiB");
    std::copy(rom_image.begin(),rom_image.end(),rom.begin());
    cartridge_image=cart;
    power_on();
  }
  void power_on() {
    // The SPI loader reads 4 bytes of header, then 4 more, then the image,
    // at 16 MHz SCK; a bad header stops it early.
    const auto &c=cartridge_image;
    auto byte=[&](size_t i) -> uint8_t { return i<c.size() ? c[i]:0xff; };
    uint32_t length=0;bool good=c.size()>=8 && byte(0)=='C' && byte(1)=='A' && byte(2)=='R' && byte(3)=='T';
    size_t read=4;
    if(good) {
      read=8;length=uint32_t(byte(4)|byte(5)<<8|byte(6)<<16);
      good=length>=8 && length<=CART_MAX;
      if(good) read=length;
    }
    cart_present=good;cart_size=good ? length:0;
    if(good) for(uint32_t i=0;i<length;++i) sdram[CART_SDRAM+i]=byte(i);
    cart_loaded_at=10000+double(read+4)*8*CPU_HZ/16e6;
    cpu.reset();
  }

  // ---- bus ----
  uint8_t read(uint16_t address) {
    if(address&0x8000) return rom[address&0x7fff];
    if(address<0x4000) return ram[address];
    const uint8_t r=uint8_t(address);
    switch(address>>8) {
      case 0x44: return blitter_read(r);
      case 0x45: return video_read(r);
      case 0x46: return io_read(r);
      case 0x47: return cartridge_read(r);
    }
    return 0;
  }
  void write(uint16_t address,uint8_t value) {
    if(address<0x4000) { ram[address]=value;return; }
    if(address==0x403f) { diagnostic=value;if(on_diagnostic) on_diagnostic(value);return; }
    const uint8_t r=uint8_t(address);
    switch(address>>8) {
      case 0x44: blitter_write(r,value);break;
      case 0x45: video_write(r,value);break;
      case 0x46: io_write(r,value);break;
      case 0x47: cartridge_write(r,value);break;
    }
  }
  double now() const { return double(cpu.cycles); }

  // ---- running ----
  // Runs until the next picture is complete; returns false if the CPU stopped.
  bool run_frame() {
    picture_ready=false;
    const uint64_t limit=cpu.cycles+uint64_t(4*FRAME);
    while(!picture_ready && cpu.cycles<limit) {
      const double event=next_event();
      while(now()<event && !cpu.stopped) cpu.step();
      if(cpu.stopped && now()<event) cpu.cycles=uint64_t(std::ceil(event));
      service();
    }
    advance_audio();
    return picture_ready;
  }
  double next_event() const {
    double e=next_present;
    if(next_row>=0) e=std::min(e,row_time);
    if(busy) e=std::min(e,busy_until);
    return e;
  }
  void service() {
    if(busy && now()>=busy_until) finish_blit();
    if(next_row>=0 && now()>=row_time) compose_row();
    if(now()>=next_present) present();
  }
  double row_line(int r) const { return r<2 ? 30.0:34.0+2*r; }
  void present() {
    ++frames;++frame_index;
    if(request) {
      if(request_swap) { display_bank=!display_bank;front=!front; }
      if(request_planes) {
        warp_bank=!warp_bank;warp_front=!warp_front;
        plane_enable=held_enable;
        for(int p=0;p<2;++p) { plane_x[p]=held_x[p];plane_y[p]=held_y[p]; }
      }
      request=false;
    }
    frame_bank=display_bank;frame_display=enable;
    build_warp();
    const double frame_start=next_present-480*LINE+FRAME;
    next_present+=FRAME;
    next_row=0;row_time=frame_start+row_line(0)*LINE;
  }

  // ---- video control ----
  uint8_t video_read(uint8_t r) {
    switch(r) {
      case 0x00: return uint8_t((request && request_swap)|enable<<1|front<<2|(request && request_planes)<<3);
      case 0x01: return enable;
      case 0x02: return frames;
      case 0x04: return palette_index;
    }
    return 0;
  }
  void video_write(uint8_t r,uint8_t v) {
    if(r>=0x40 && r<0x80) { warp_parameters[(!warp_front)*64+(r&63)]=v;return; }
    const bool map=tile_pointer&0x1000;
    switch(r) {
      case 0x01:
        enable=v&1;
        if((v&6) && !request) {
          request=true;request_swap=v&2;request_planes=v&4;
          if(request_planes) { held_enable=staged_enable;for(int p=0;p<2;++p) { held_x[p]=staged_x[p];held_y[p]=staged_y[p]; } }
        }
        break;
      case 0x04: palette_index=v;break;
      case 0x05: palette_low=v;break;
      case 0x06: palette[palette_index++]=uint16_t((v&15)<<8|palette_low);break;
      case 0x08: staged_enable=v&3;break;
      case 0x09: staged_x[0]=uint16_t((staged_x[0]&0x100)|v);break;
      case 0x0a: staged_x[0]=uint16_t((staged_x[0]&0xff)|(v&1)<<8);break;
      case 0x0b: staged_y[0]=v;break;
      case 0x0c: staged_x[1]=uint16_t((staged_x[1]&0x100)|v);break;
      case 0x0d: staged_x[1]=uint16_t((staged_x[1]&0xff)|(v&1)<<8);break;
      case 0x0e: staged_y[1]=v;break;
      case 0x10: tile_pointer=uint16_t((tile_pointer&0x1f00)|v);break;
      case 0x11: tile_pointer=uint16_t((tile_pointer&0xff)|(v&0x1f)<<8);break;
      case 0x12: tile_byte[0]=v;break;
      case 0x13:
        if(map) { maps[tile_pointer&0xfff]=uint16_t(v<<8|tile_byte[0]);tile_pointer=(tile_pointer+1)&0x1fff; }
        else tile_byte[1]=v;
        break;
      case 0x14: tile_byte[2]=v;break;
      case 0x15:
        if(!map) {
          if(!(tile_pointer&0x800)) patterns[tile_pointer&0x7ff]=uint32_t(v)<<24|tile_byte[2]<<16|tile_byte[1]<<8|tile_byte[0];
          tile_pointer=(tile_pointer+1)&0x1fff;
        }
        break;
    }
  }

  // ---- warp: the table builder's arithmetic, done at once ----
  int32_t parameter32(unsigned bank,unsigned offset) const {
    uint32_t v=0;for(unsigned b=0;b<4;++b) v|=uint32_t(warp_parameters[bank*64+offset+b])<<(8*b);
    return int32_t(v);
  }
  void build_warp() {
    const unsigned bank=warp_bank;
    const uint8_t mode=warp_parameters[bank*64];
    warp_on=mode&1;warp_rows=mode&2;
    if(!warp_on) return;
    const uint32_t origin=(warp_parameters[bank*64+1]|(warp_parameters[bank*64+2]&15)<<8);
    struct S { bool on,half; int64_t num,dnum,den,dden,k; } span[2];
    for(int p=0;p<2;++p) {
      const unsigned o=p ? 32:8;
      span[p]={bool(warp_parameters[bank*64+o]&1),bool(warp_parameters[bank*64+o]&2),
               parameter32(bank,o+4),parameter32(bank,o+8),parameter32(bank,o+12),parameter32(bank,o+16),parameter32(bank,o+20)};
    }
    const unsigned last=warp_rows ? 204:320;
    for(unsigned s=0;s<last;++s) {
      WarpEntry e;
      for(int p=0;p<2;++p) {
        const int32_t num=int32_t(span[p].num),den=int32_t(span[p].den),k=int32_t(span[p].k);
        if(!(span[p].on && den>0 && num>=0 && int64_t(num)<int64_t(den)*256)) continue;
        e.half=span[p].half;e.u=uint8_t(num/den);
        if(k<0 || int64_t(k)>=int64_t(den)<<16) { e.w=0xffff;e.valid=k>=0; }
        else { e.w=uint16_t(int64_t(k)/den);e.valid=true; }
        break;
      }
      const uint32_t center=warp_rows ? 160:102;
      e.texel=((origin<<12)-uint32_t(e.w)*center)&0xffffff;
      warp_table[s]=e;
      for(int p=0;p<2;++p) { span[p].num=int32_t(span[p].num+span[p].dnum);span[p].den=int32_t(span[p].den+span[p].dden); }
    }
  }
  // A plane pixel: 0 if transparent, else 0x100 | bank << 4 | index.
  uint16_t tile_pixel(unsigned plane,unsigned map_x,unsigned map_y) const {
    const uint16_t entry=maps[(plane<<11)|((map_y>>3)&31)<<6|((map_x>>3)&63)];
    unsigned row=map_y&7;if(entry&0x800) row^=7;
    unsigned fine=map_x&7;if(entry&0x400) fine^=7;
    const unsigned index=(patterns[(entry&0xff)<<3|row]>>(4*fine))&15;
    return index ? uint16_t(0x100|(entry>>12)<<4|index):0;
  }
  uint16_t warp_pixel(unsigned x,unsigned y) {
    if(warp_rows) {
      const WarpEntry &e=warp_table[y];
      const uint32_t texel=(e.texel+uint32_t(e.w)*x)&0xffffff;
      if(!e.valid || (texel>>20)) return 0;
      return tile_pixel(0,(e.half?256:0)+((texel>>12)&255),e.u);
    }
    const WarpEntry &e=warp_table[x];
    const uint32_t texel=(e.texel+uint32_t(e.w)*y)&0xffffff;
    if(!e.valid || (texel>>20)) return 0;
    return tile_pixel(0,(e.half?256:0)+e.u,(texel>>12)&255);
  }
  void compose_row() {
    const unsigned y=unsigned(next_row);
    uint16_t *out=&building[y*WIDTH];
    if(!frame_display) std::fill(out,out+WIDTH,0);
    else {
      const uint32_t base=SURFACE0+(frame_bank?BANK_BIT:0)+y*640;
      for(unsigned x=0;x<WIDTH;++x) {
        uint16_t back=0,front_pixel=0;
        if(plane_enable&1) back=warp_on ? warp_pixel(x,y):tile_pixel(0,(plane_x[0]+x)&511,(plane_y[0]+y)&255);
        if(plane_enable&2) front_pixel=tile_pixel(1,(plane_x[1]+x)&511,(plane_y[1]+y)&255);
        const uint16_t object=uint16_t(sdram[base+2*x]|sdram[base+2*x+1]<<8);
        const bool covered=object&0x1000,above=object&0x800;
        int index=-1;
        if(front_pixel && !(covered && above)) index=front_pixel&0xff;
        else if(covered) index=object&0xff;
        else if(back) index=back&0xff;
        out[x]=index<0 ? 0:palette[unsigned(index)];
      }
    }
    if(++next_row>=int(HEIGHT)) {
      next_row=-1;picture.swap(building);picture_ready=true;++pictures;
    } else row_time=frame_start_of_rows()+row_line(next_row)*LINE;
  }
  double frame_start_of_rows() const { return next_present-480*LINE; }

  // ---- blitter ----
  uint8_t blitter_read(uint8_t r) {
    if(r>=0x40 && r<0x40+36) return staging[r-0x40];
    if(r>=0x0c && r<0x20) return uint8_t(counters[(r-0x0c)/4]>>(8*(r&3)));
    if(r>=0x20 && r<0x24) return 0;
    switch(r) {
      case 0x00: return 0xcb;
      case 0x01: return 1;
      case 0x02: return uint8_t((!busy && !done)|busy<<1|done<<2|(done && result_error)<<3|rejected<<4|1<<6|irq_enable<<7);
      case 0x04: return irq_enable;
      case 0x05: return result_error;
      case 0x06: return uint8_t(result_tag);
      case 0x07: return uint8_t(result_tag>>8);
      case 0x08: case 0x09: case 0x0a: case 0x0b: return uint8_t(result_data>>(8*(r&3)));
    }
    return 0;
  }
  void blitter_write(uint8_t r,uint8_t v) {
    if(r>=0x40 && r<0x40+36) { staging[r-0x40]=v;return; }
    if(r==0x04) { irq_enable=v&1;return; }
    if(r!=0x03) return;
    if(v&4) rejected=false;
    if((v&2) && done) { done=false;return; }   // acknowledge and submit in one write rejects the submit
    if(v&1) {
      if(busy || done) { rejected=true;return; }
      submitted=staging;busy=true;busy_until=now()+blit_cost(submitted);
    }
  }
  uint32_t field(unsigned offset,unsigned bytes) const {
    uint32_t v=0;for(unsigned b=0;b<bytes;++b) v|=uint32_t(submitted[offset+b])<<(8*b);return v;
  }
  static int signed12(uint32_t v) { v&=4095;return v&2048 ? int(v)-4096:int(v); }
  // Estimated graphics-clock work, in CPU cycles: about one 64 MHz clock per
  // pixel written plus a source read per pixel drawn, and a fixed start-up.
  double blit_cost(const std::array<uint8_t,36> &d) const {
    const unsigned op=d[0]&3;
    if(op>=2) return 6;
    const unsigned w=d[23]|(d[24]&7)<<8,h=d[25]|(d[26]&7)<<8;
    const double pixels=double(w)*h;
    return 4+(op==1 ? pixels*0.75:pixels*1.6)/8.0;
  }
  void finish_blit() {
    busy=false;done=true;++blits;
    result_tag=uint16_t(field(3,2));result_data=0;result_error=0;
    const uint8_t flags=submitted[0];const unsigned op=flags&3;
    if(op>=2) {
      if(flags&0xfc) { result_error=5;return; }
      const uint32_t address=field(8,3)&0x7fffff;
      if(op==2) surface_write_check(address),sdram[address]=submitted[35];
      else result_data=sdram[address];
      return;
    }
    if(flags&0x80) { result_error=5;return; }
    BlitDescriptor c{};
    c.fill=op==1;c.fill_covered=flags&4;c.bpp4=flags&8;c.flip_x=flags&16;c.flip_y=flags&32;c.transparent=flags&64;
    c.fill_index=submitted[1];c.palette=submitted[2]&15;c.band=submitted[2]>>4;
    c.source=field(5,3);c.destination=field(8,3);
    c.source_width=field(11,2);c.source_height=field(13,2);c.source_stride=field(15,2);c.destination_stride=field(17,2);
    c.x=signed12(field(19,2));c.y=signed12(field(21,2));c.width=field(23,2);c.height=field(25,2);
    c.clip_x0=field(27,2);c.clip_y0=field(29,2);c.clip_x1=field(31,2);c.clip_y1=field(33,2);
    if((c.source>>23) || (c.destination>>23) || (c.source_width>>9) || (c.source_height>>9) || (c.width>>11) || (c.height>>11) ||
       (c.clip_x0>>10) || (c.clip_y0>>10) || (c.clip_x1>>10) || (c.clip_y1>>10) || (field(19,2)>>12) || (field(21,2)>>12)) { result_error=5;return; }
    result_error=uint8_t(blit(c));
  }
  struct BlitDescriptor {
    uint32_t source,destination,source_width,source_height,source_stride,destination_stride,width,height,clip_x0,clip_y0,clip_x1,clip_y1;
    int x,y; bool fill,fill_covered,bpp4,flip_x,flip_y,transparent; uint8_t fill_index,palette,band;
  };
  // The blitter's contract, as sim/scaled-blitter-model.hpp states it.
  unsigned blit(const BlitDescriptor &c) {
    if(c.width==0 || c.height==0 || c.width>1024 || c.height>1024 ||
       (!c.fill && (c.source_width==0 || c.source_height==0 || c.source_width>256 || c.source_height>256))) return 1;
    const uint64_t row=c.bpp4 ? (c.source_width+1)/2:c.source_width;
    if(c.destination%2 || c.destination_stride%2 || c.destination_stride<640 || (!c.fill && c.source_stride<row)) return 2;
    const uint64_t destination_end=uint64_t(c.destination)+203ull*c.destination_stride+640;
    const uint64_t source_end=c.fill ? 0:uint64_t(c.source)+(c.source_height-1ull)*c.source_stride+row;
    if(destination_end>sdram.size() || (!c.fill && source_end>sdram.size())) return 3;
    if(!c.fill && c.source<destination_end && c.destination<source_end) return 4;
    surface_write_check(c.destination);
    const int left=std::max({0,c.x,int(c.clip_x0)}),right=std::min({320,c.x+int(c.width),int(c.clip_x1)});
    const int top=std::max({0,c.y,int(c.clip_y0)}),bottom=std::min({204,c.y+int(c.height),int(c.clip_y1)});
    uint32_t samples=0,pixels=0;
    for(int y=top;y<bottom;++y) for(int x=left;x<right;++x) {
      ++samples;
      unsigned index=c.fill_index;
      if(!c.fill) {
        unsigned sx=unsigned(x-c.x)*c.source_width/c.width,sy=unsigned(y-c.y)*c.source_height/c.height;
        if(c.flip_x) sx=c.source_width-1-sx;
        if(c.flip_y) sy=c.source_height-1-sy;
        index=sdram[c.source+sy*c.source_stride+(c.bpp4 ? sx/2:sx)];
        if(c.bpp4) index=(index>>(4*(sx%2)))&15;
        if(c.transparent && index==0) continue;
        if(c.bpp4) index|=unsigned(c.palette)<<4;
      }
      const uint32_t address=c.destination+unsigned(y)*c.destination_stride+unsigned(x)*2;
      const unsigned word=c.fill && !c.fill_covered ? 0:0x1000|(unsigned(c.band)<<8)|index;
      sdram[address]=uint8_t(word);sdram[address+1]=uint8_t(word>>8);++pixels;
    }
    counters[1]=samples;counters[2]=pixels;
    return 0;
  }
  void surface_write_check(uint32_t address) {
    const bool in_surfaces=(address>>(18+1))==(SURFACE0>>(18+1));
    const bool bank=address&BANK_BIT;
    if(enable && in_surfaces && (bank==display_bank || (request && request_swap)) && fault.empty())
      fault="graphics write into the surface the scanout owns";
  }

  // ---- I/O page ----
  uint8_t io_read(uint8_t r) {
    if(r==0x00) return buttons;
    if(r==0x01) return audio_enable;
    if(r==0x02) return audio_enable;
    if((r&0xf8)==0x20) {
      const unsigned t=(r>>2)&1;update_timers();
      switch(r&3) {
        case 0: return timer_run[t];
        case 1: return uint8_t(timer_held[t]);
        case 2: return uint8_t(timer_held[t]>>8);
        case 3: return uint8_t(timer_held[t]>>16);
      }
    }
    return 0;
  }
  uint64_t timer_seen=0;
  void update_timers() {
    const uint64_t elapsed=cpu.cycles-timer_seen;timer_seen=cpu.cycles;
    for(int t=0;t<2;++t) if(timer_run[t]) {
      timer_divider[t]+=elapsed;
      while(timer_divider[t]>=8000 && timer_count[t]<5999999) { timer_divider[t]-=8000;++timer_count[t]; }
    }
  }
  void io_write(uint8_t r,uint8_t v) {
    if((r&0xf8)==0x20) {
      const unsigned t=(r>>2)&1;update_timers();
      if((r&3)==0) {
        timer_run[t]=v&1;
        if(v&2) { timer_count[t]=0;timer_divider[t]=0;timer_held[t]=0; }
      } else if((r&3)==1) timer_held[t]=timer_count[t];
      return;
    }
    if(r==0x02 || (r&0xf0)==0x10) advance_audio();
    if(r==0x02) { audio_enable=v&1;return; }
    if((r&0xf0)!=0x10) return;
    Voice &vc=voice[(r>>2)&3];
    switch(r&3) {
      case 0: staged_step=v;break;
      case 1: vc.step=uint16_t(v<<8|staged_step);break;
      case 2: vc.volume=v;break;
      case 3: vc.gate=v&1;vc.noise=v&2;break;
    }
  }
  // The sound block ticks at 1 MHz: every 8 CPU cycles.
  void advance_audio() {
    const double ticks_per_sample=1e6/sample_rate;
    while(audio_cycle+8<=now()) {
      audio_cycle+=8;
      for(Voice &vc:voice) {
        const uint32_t next=(vc.phase+vc.step)&0x1fffff;
        if(!(vc.phase&0x100000) && (next&0x100000)) vc.shift=uint16_t(((vc.shift<<1)|(((vc.shift>>14)^(vc.shift>>13))&1))&0x7fff);
        vc.phase=next;
      }
      sample_acc+=1;
      if(sample_acc>=ticks_per_sample) {
        sample_acc-=ticks_per_sample;
        int left=0,right=0;
        if(audio_enable) for(const Voice &vc:voice) {
          if(!vc.gate) continue;
          const bool high=vc.noise ? (vc.shift&1):bool(vc.phase&0x100000);
          const int l=(vc.volume&15)<<9,r=(vc.volume>>4)<<9;
          left+=high ? l:-l;right+=high ? r:-r;
        }
        audio.push_back(int16_t(left));audio.push_back(int16_t(right));
      }
    }
  }

  // ---- cartridge ----
  bool cart_usable() const { return now()>=cart_loaded_at && cart_present; }
  bool cart_ready() const { return cart_usable() && now()>=cart_ready_at; }
  uint8_t cartridge_read(uint8_t r) {
    const bool loaded=now()>=cart_loaded_at;
    switch(r) {
      case 0: return uint8_t(cart_ready()<<7|(!loaded)<<6|cart_usable());
      case 4: {
        if(!cart_ready()) return 0;
        const uint8_t v=sdram[CART_SDRAM+(cart_offset&0x3fffff)];
        if((cart_offset&3)==3) cart_ready_at=now()+4;
        cart_offset=(cart_offset+1)&0xffffff;return v;
      }
      case 5: return cart_usable() ? uint8_t(cart_size):0;
      case 6: return cart_usable() ? uint8_t(cart_size>>8):0;
      case 7: return cart_usable() ? uint8_t(cart_size>>16):0;
    }
    return 0;
  }
  void cartridge_write(uint8_t r,uint8_t v) {
    if(r==1) cart_staging[0]=v;
    else if(r==2) cart_staging[1]=v;
    else if(r==3) { cart_offset=uint32_t(v<<16|cart_staging[1]<<8|cart_staging[0]);cart_ready_at=now()+4; }
  }
};
