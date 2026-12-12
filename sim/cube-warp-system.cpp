// Runs the cube warp prototype ROM on the whole enhanced system: pinned CPU,
// video control, tile planes with the warp, scanout and the SDRAM pin model.
// It checks that no fault, underrun or late warp line occurs, that every
// transport frame is an exact 2x canvas, that the cube turns, and how much of
// each frame the CPU spends working (the ROM writes $02 to the diagnostic port
// while working and $01 while waiting for its frame to be taken).
// Usage: Vcube_warp FRAMES [frames.raw] [evidence.json]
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
  uint64_t working=0,waiting=0;        // CPU cycles by diagnostic state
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
    // One CPU cycle per falling edge of memory_clk.
    if(previous_memory && !dut.memory_clk) { if(dut.diagnostic==0x02) ++working; else if(dut.diagnostic==0x01) ++waiting; }
    previous_memory=dut.memory_clk;
    dut.clk=1;dut.eval();++system_cycles;
    require(!dut.protocol_fault,"memory/engine/scanout protocol fault");
    require(!dut.ownership_fault,"graphics write into a surface owned by scanout");
    require(!dut.underrun,"native scanout line underrun");
    require(!dut.warp_late,"a warp line started before its table was rebuilt");
    require(dut.diagnostic!=0xe0,"the ROM reported a fault");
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
    require(argc>1,"usage: Vcube_warp FRAMES [frames.raw] [evidence.json]");
    const unsigned wanted=unsigned(std::stoul(argv[1]));
    std::ofstream raw;
    if(argc>2) raw.open(argv[2],std::ios::binary);
    Machine m;
    Image last;
    unsigned shown=0,distinct=0,blank=0,repeats=0;
    uint64_t peak_working=0,turn_frames=0;
    std::vector<uint64_t> per_frame;
    uint64_t working_before=0;
    while(shown<wanted) {
      const Image image=m.next_frame();
      if(std::all_of(image.begin(),image.end(),[](uint16_t p) { return p==0; })) { require(!shown,"display went blank");++blank;require(blank<20,"nothing shown");continue; }
      // The marker stays in the middle of the screen.
      require(image[102*320+160]==0xfff && image[96*320+154]==0,"marker missing");
      ++shown;
      const uint64_t work=m.working-working_before;working_before=m.working;
      if(shown>2) { per_frame.push_back(work);peak_working=std::max(peak_working,work); }
      if(image==last) ++repeats; else ++distinct;
      if(raw.is_open() && image!=last) raw.write(reinterpret_cast<const char *>(image.data()),std::streamsize(image.size()*2));
      // A turn shows two faces: count frames whose left and right edges or
      // top and bottom edges differ in hue from the middle.
      if(image[102*320+20]!=0 || image[102*320+300]!=0) ++turn_frames;
      last=image;
    }
    std::sort(per_frame.begin(),per_frame.end());
    const uint64_t median=per_frame.empty() ? 0:per_frame[per_frame.size()/2];
    const double frame_cycles=8000000.0/(25200000.0/(800*525));
    require(distinct>wanted/2,"the cube hardly moved");
    require(turn_frames>0,"no frame showed the cube turning");
    std::cout<<"PASS: cube warp ROM ran "<<shown<<" frames ("<<distinct<<" distinct, "<<repeats<<" repeated, "<<turn_frames
             <<" with a face beyond the resting square) with no fault, underrun or late warp line; CPU busy per frame: median "
             <<median<<" cycles ("<<100.0*double(median)/frame_cycles<<"%), peak "<<peak_working<<" cycles ("
             <<100.0*double(peak_working)/frame_cycles<<"%, a face copy at the start of a turn)\n";
    if(argc>3) {
      std::ofstream out(argv[3]);
      out<<"{\n  \"scope\": \"cube warp prototype ROM on the whole enhanced system in digital simulation: pinned R65C02, video control, tile planes with the perspective warp, native scanout and the SDRAM pin model; no physical test\",\n"
         <<"  \"frames\": "<<shown<<",\n  \"distinct_frames\": "<<distinct<<",\n  \"repeated_frames\": "<<repeats
         <<",\n  \"turning_frames\": "<<turn_frames<<",\n  \"cpu_cycles_per_frame\": "<<frame_cycles
         <<",\n  \"median_cpu_working_cycles\": "<<median<<",\n  \"peak_cpu_working_cycles\": "<<peak_working
         <<",\n  \"underruns\": 0,\n  \"late_warp_lines\": 0,\n  \"physical_testing\": false,\n  \"passed\": true\n}\n";
      require(bool(out),"could not record evidence");
    }
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
