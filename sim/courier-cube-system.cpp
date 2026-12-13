// Runs the cube edition of Circuit Courier on the whole enhanced system:
// pinned CPU, video control, tile planes with the warp, the blitter, sound,
// scanout and the SDRAM pin model. With no input the ROM turns the cube on
// its title and then plays its attract demo, in which the courier walks to
// the packets across the cube's edges. The check requires no fault, underrun
// or late warp line, a turn on the title, a turn in the demo where the courier
// crossed an edge, and a packet delivered. It reads the ROM's state from the
// diagnostic port: $80 | packets << 4 | turning << 3 | demo << 2 | state.
// Usage: Vcourier_cube FRAMES [frames.raw] [evidence.json]
// frames.raw receives every distinct 320x204 frame as RGB444 words.
#include "Venhanced_system.h"
#include "verilated.h"
#include "sdram-model.hpp"
#include <algorithm>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }
using Image=std::vector<uint16_t>;

struct Machine {
  Venhanced_system dut;
  SdramModel memory;
  uint64_t next_system=0,next_video=7001,next_audio=4321,system_cycles=0;
  const uint64_t system_half=15625,video_half=39683,audio_half=81380;
  const unsigned cpu_divide=8;
  std::vector<uint16_t> capture=std::vector<uint16_t>(640*480);
  uint64_t captured=0;
  bool frame_ready=false,previous_memory=false;
  // What the ROM reported: $80 | packets << 4 | turning << 3 | demo << 2 | state.
  bool title_turned=false,demo_played=false,demo_turned=false;
  unsigned best_score=0;
  void seen(uint8_t d) {
    if(!(d&0x80)) return;
    const unsigned state=d&3;
    if(state==0 && (d&0x08)) title_turned=true;
    if(state==1 && (d&0x04)) { demo_played=true; if(d&0x08) demo_turned=true; best_score=std::max(best_score,unsigned(d>>4&7)); }
  }
  Machine() {
    dut.clk=0;dut.memory_clk=0;dut.video_clk=0;dut.audio_clk=0;dut.reset=1;dut.video_reset=1;dut.audio_reset=1;
    dut.buttons=0;dut.dq_in=0;dut.eval();
    memory.expect_initialization();
    while(system_cycles<64) step();
    dut.reset=0;dut.video_reset=0;dut.audio_reset=0;
  }
  void system_edge() {
    if(dut.clk) {
      dut.clk=0;dut.dq_in=memory.dq();dut.eval();
      memory.edge({bool(dut.sdram_cke),bool(dut.sdram_cs_n),bool(dut.sdram_ras_n),bool(dut.sdram_cas_n),bool(dut.sdram_we_n),bool(dut.dq_oe),
                   uint16_t(dut.sdram_a),uint8_t(dut.sdram_ba),uint8_t(dut.sdram_dqm),uint32_t(dut.dq_out)});
      dut.dq_in=memory.dq();dut.eval();
      return;
    }
    dut.memory_clk=(system_cycles%cpu_divide)<cpu_divide/2;
    if(previous_memory && !dut.memory_clk) seen(dut.diagnostic);
    previous_memory=dut.memory_clk;
    dut.clk=1;dut.eval();++system_cycles;
    require(!dut.protocol_fault,"memory/engine/scanout protocol fault");
    require(!dut.ownership_fault,"graphics write into a surface owned by scanout");
    require(!dut.underrun,"native scanout line underrun");
    require(!dut.warp_late,"a warp line started before its table was rebuilt");
    require(dut.diagnostic!=0xef,"the ROM reported a platform fault");
  }
  void video_edge() {
    dut.video_clk=!dut.video_clk;dut.eval();
    if(!dut.video_clk) return;
    if(dut.video_de) {
      capture[dut.video_y*640u+dut.video_x]=dut.video_rgb;++captured;
      if(dut.video_x==639 && dut.video_y==479) { require(captured==640u*480u,"short transport frame");captured=0;frame_ready=true; }
    }
  }
  void audio_edge() { dut.audio_clk=!dut.audio_clk;dut.eval(); }
  void step() {
    if(next_system<=next_video && next_system<=next_audio) { next_system+=system_half;system_edge(); }
    else if(next_video<=next_audio) { next_video+=video_half;video_edge(); }
    else { next_audio+=audio_half;audio_edge(); }
  }
  Image next_frame() {
    frame_ready=false;
    const uint64_t deadline=system_cycles+3000000;
    while(!frame_ready && system_cycles<deadline) step();
    require(frame_ready,"no transport frame");
    Image image(320*204);
    for(unsigned y=0;y<480;++y) for(unsigned x=0;x<640;++x) {
      const uint16_t pixel=capture[y*640+x];
      if(y<36 || y>=444) require(pixel==0,"bar rows are not black");
      else if((x%2)==0 && ((y-36)%2)==0) image[((y-36)/2)*320+x/2]=pixel;
      else require(pixel==image[((y-36)/2)*320+x/2],"canvas is not an exact 2x replication");
    }
    return image;
  }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    require(argc>1,"usage: Vcourier_cube FRAMES [frames.raw] [evidence.json]");
    const unsigned wanted=unsigned(std::stoul(argv[1]));
    std::ofstream raw;
    if(argc>2) raw.open(argv[2],std::ios::binary);
    Machine m;
    Image last;
    unsigned shown=0,distinct=0,blank=0,wide=0;
    while(shown<wanted) {
      const Image image=m.next_frame();
      if(std::all_of(image.begin(),image.end(),[](uint16_t p) { return p==0; })) { require(!shown,"display went blank");++blank;require(blank<20,"nothing shown");continue; }
      ++shown;
      if(image!=last) { ++distinct;if(raw.is_open()) raw.write(reinterpret_cast<const char *>(image.data()),std::streamsize(image.size()*2)); }
      // At rest the face fills x 32-287; a turn shows a face beyond it.
      bool beyond=false;
      for(unsigned y=40;y<140 && !beyond;y+=4) beyond=image[y*320+16]!=0 || image[y*320+303]!=0;
      if(beyond) ++wide;
      last=image;
    }
    require(m.title_turned,"the title never turned the cube");
    require(m.demo_played,"the attract demo never started");
    require(m.demo_turned,"the demo courier never crossed an edge");
    require(m.best_score>0,"the demo courier collected no packet");
    require(wide>0,"no frame showed a face beyond the resting square");
    require(distinct>wanted/2,"the picture hardly changed");
    std::cout<<"PASS: cube Courier ROM ran "<<shown<<" frames ("<<distinct<<" distinct, "<<wide
             <<" showing a turn) with no fault, underrun or late warp line; the title turned the cube, and the demo courier crossed an edge and collected "
             <<m.best_score<<" packet(s)\n";
    if(argc>3) {
      std::ofstream out(argv[3]);
      out<<"{\n  \"scope\": \"cube edition of Circuit Courier on the whole enhanced system in digital simulation: pinned R65C02, video control, tile planes with the perspective warp, blitter, sound, native scanout and the SDRAM pin model; no physical test\",\n"
         <<"  \"frames\": "<<shown<<",\n  \"distinct_frames\": "<<distinct<<",\n  \"turning_frames\": "<<wide
         <<",\n  \"demo_crossed_edge\": true,\n  \"demo_packets\": "<<m.best_score
         <<",\n  \"underruns\": 0,\n  \"late_warp_lines\": 0,\n  \"physical_testing\": false,\n  \"passed\": true\n}\n";
      require(bool(out),"could not record evidence");
    }
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
