// Runs the cube triangle prototype ROM (firmware/cube-3d.s) on the whole
// enhanced system: pinned CPU, blitter with the triangle engine, video control,
// scanout and the SDRAM pin model. It checks that no fault or underrun occurs,
// that every transport frame is an exact 2x canvas, that the cube turns, and
// measures how often a new frame is drawn and where the time goes: the ROM
// writes $02 to the diagnostic port while working, $03 while waiting for the
// blitter (each plus $10 while drawing a turn) and $01 while waiting for its swap.
// Usage: Vcube_3d FRAMES [frames.raw] [evidence.json]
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
  uint64_t working=0,waiting=0,blitting=0,presented=0;   // CPU cycles by diagnostic state; frames drawn
  uint8_t previous_diagnostic=0;
  bool drawing_turn=false;           // a turn frame was drawn since this was cleared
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
    if(previous_memory && !dut.memory_clk) {
      const unsigned code=dut.diagnostic&0xef;
      if(code==0x02) ++working; else if(code==0x03) ++blitting; else if(code==0x01) ++waiting;
      if(dut.diagnostic&0x10) drawing_turn=true;
      if(dut.diagnostic==0x01 && previous_diagnostic!=0x01) ++presented;
      previous_diagnostic=dut.diagnostic;
    }
    previous_memory=dut.memory_clk;
    dut.clk=1;dut.eval();++system_cycles;
    require(!dut.protocol_fault,"memory/engine/scanout protocol fault");
    require(!dut.ownership_fault,"graphics write into a surface owned by scanout");
    require(!dut.underrun,"native scanout line underrun");
    require(dut.diagnostic<0xe0,"the ROM reported fault $"+std::to_string(dut.diagnostic)+" after "+std::to_string(system_cycles)+" system cycles");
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

struct Sample { uint64_t work,blit,drawn; bool turning; };

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    require(argc>1,"usage: Vcube_3d FRAMES [frames.raw] [evidence.json]");
    const unsigned wanted=unsigned(std::stoul(argv[1]));
    std::ofstream raw;
    if(argc>2) raw.open(argv[2],std::ios::binary);
    Machine m;
    Image last;
    unsigned shown=0,distinct=0,blank=0,repeats=0;
    uint64_t turn_frames=0,work_before=0,blit_before=0,drawn_before=0;
    std::vector<Sample> samples;
    while(shown<wanted) {
      const Image image=m.next_frame();
      // The screen is black while the ROM builds the six face textures.
      if(std::all_of(image.begin(),image.end(),[](uint16_t p) { return p==0; })) { require(!shown,"display went blank");++blank;require(blank<120,"nothing shown");continue; }
      require(image[102*320+160]==0xfff && image[96*320+154]==0,"marker missing");
      ++shown;
      // Turning: the ROM drew a turn frame during this video frame.
      const bool turning=m.drawing_turn;m.drawing_turn=false;
      if(turning) ++turn_frames;
      if(shown>2) samples.push_back({m.working-work_before,m.blitting-blit_before,m.presented-drawn_before,turning});
      work_before=m.working;blit_before=m.blitting;drawn_before=m.presented;
      if(image==last) ++repeats; else ++distinct;
      if(raw.is_open() && image!=last) raw.write(reinterpret_cast<const char *>(image.data()),std::streamsize(image.size()*2));
      last=image;
    }
    const double frame_cycles=8000000.0/(25200000.0/(800*525));
    // Per video frame: drawn frames, CPU working and waiting on the blitter, at rest and turning.
    double drawn[2]={0,0},work[2]={0,0},blit[2]={0,0},count[2]={0,0};
    uint64_t peak_work=0,peak_blit=0;
    for(const Sample &s:samples) {
      const int k=s.turning ? 1:0;
      drawn[k]+=double(s.drawn);work[k]+=double(s.work);blit[k]+=double(s.blit);count[k]+=1;
      peak_work=std::max(peak_work,s.work);peak_blit=std::max(peak_blit,s.blit);
    }
    const double rate=25200000.0/(800*525);
    auto fps=[&](int k) { return count[k] ? rate*drawn[k]/count[k]:0.0; };
    auto share=[&](const double *v,int k) { return count[k] ? 100.0*v[k]/count[k]/frame_cycles:0.0; };
    require(distinct>wanted/3,"the cube hardly moved");
    require(turn_frames>0,"no frame showed the cube turning");
    std::cout<<"PASS: cube triangle ROM ran "<<shown<<" frames after "<<blank<<" blank ones while the textures were built ("<<distinct
             <<" distinct, "<<repeats<<" repeated, "<<turn_frames<<" turning) with no fault or underrun\n"
             <<"  at rest: "<<fps(0)<<" frames drawn a second, CPU working "<<share(work,0)<<"%, waiting on the blitter "<<share(blit,0)<<"%\n"
             <<"  turning: "<<fps(1)<<" frames drawn a second, CPU working "<<share(work,1)<<"%, waiting on the blitter "<<share(blit,1)<<"%\n"
             <<"  peak in one video frame: working "<<peak_work<<" cycles, waiting on the blitter "<<peak_blit<<" cycles\n";
    if(argc>3) {
      std::ofstream out(argv[3]);
      out<<"{\n  \"scope\": \"cube triangle prototype ROM on the whole enhanced system in digital simulation: pinned R65C02, blitter with the textured-triangle engine, video control, native scanout and the SDRAM pin model; no physical test\",\n"
         <<"  \"frames\": "<<shown<<",\n  \"blank_frames_while_building\": "<<blank<<",\n  \"distinct_frames\": "<<distinct<<",\n  \"repeated_frames\": "<<repeats
         <<",\n  \"turning_frames\": "<<turn_frames<<",\n  \"cpu_cycles_per_frame\": "<<frame_cycles
         <<",\n  \"drawn_per_second_at_rest\": "<<fps(0)<<",\n  \"drawn_per_second_turning\": "<<fps(1)
         <<",\n  \"cpu_working_percent_at_rest\": "<<share(work,0)<<",\n  \"cpu_working_percent_turning\": "<<share(work,1)
         <<",\n  \"cpu_waiting_on_blitter_percent_turning\": "<<share(blit,1)
         <<",\n  \"underruns\": 0,\n  \"physical_testing\": false,\n  \"passed\": true\n}\n";
      require(bool(out),"could not record evidence");
    }
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
