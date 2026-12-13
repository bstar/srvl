// Runs firmware/cartridge-test.s on the whole enhanced system with an SPI
// flash on the cartridge pins, and compares every value the ROM writes to the
// diagnostic port with the sequence expected for the flash image:
//   valid     a 5003-byte cartridge: the loader copies it into SDRAM, and the
//             CPU streams and seeks through it
//   erased    an all-FF flash: no cartridge
//   oversize  the right magic with a length over the 4 MB limit
// Every case also checks the 16 KB work RAM, that the loader sends exactly one
// read command, from the cartridge offset, and that it stops driving the
// flash pins once it is done.
// Usage: Vcartridge MODE [evidence.json]
#include "Venhanced_system.h"
#include "verilated.h"
#include "sdram-model.hpp"
#include "spi-flash-model.hpp"
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }
static std::string hex(unsigned v) { char b[8];std::snprintf(b,sizeof b,"$%02X",v);return b; }

constexpr uint32_t FLASH_BASE=0x100000,SDRAM_BASE=0x400000,IMAGE_BYTES=5003;
constexpr uint16_t DIAGNOSTIC=0x403f;

struct Machine {
  Venhanced_system dut;
  SdramModel memory;
  SpiFlash flash;
  uint64_t next_system=0,next_video=7001,next_audio=4321,system_cycles=0;
  const uint64_t system_half=15625,video_half=39683,audio_half=81380;
  const unsigned cpu_divide=8;
  bool previous_memory=false;
  uint64_t loaded_at=0,stream_started=0,stream_finished=0;
  std::vector<uint8_t> reports;
  Machine() {
    dut.clk=0;dut.memory_clk=0;dut.video_clk=0;dut.audio_clk=0;dut.reset=1;dut.video_reset=1;dut.audio_reset=1;
    dut.buttons=0;dut.dq_in=0;dut.flash_miso=1;dut.eval();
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
    // The bus is valid as memory_clk falls, before the CPU edge is evaluated.
    if(previous_memory && !dut.memory_clk && dut.trace_write && dut.trace_address==DIAGNOSTIC) {
      reports.push_back(dut.trace_data);
      // The first sum follows the start marker as soon as the stream ends.
      if(reports.size()>=2 && reports[reports.size()-2]==0xa2 && !stream_finished) stream_finished=system_cycles;
      else if(dut.trace_data==0xa2 && !stream_started) stream_started=system_cycles;
    }
    previous_memory=dut.memory_clk;
    dut.clk=1;dut.eval();++system_cycles;
    flash.edge(dut.flash_drive,dut.flash_clk,dut.flash_cs_n,dut.flash_mosi);
    dut.flash_miso=flash.miso;
    if(!loaded_at && flash.transactions && !dut.flash_drive) { require(dut.flash_cs_n,"flash released while selected");loaded_at=system_cycles; }
    if(loaded_at) require(!dut.flash_drive,"flash pins driven again after loading");
    require(!dut.protocol_fault,"memory/engine/scanout protocol fault");
    require(!dut.ownership_fault,"graphics write into a surface owned by scanout");
  }
  void video_edge() { dut.video_clk=!dut.video_clk;dut.eval(); }
  void audio_edge() { dut.audio_clk=!dut.audio_clk;dut.eval(); }
  void step() {
    if(next_system<=next_video && next_system<=next_audio) { next_system+=system_half;system_edge(); }
    else if(next_video<=next_audio) { next_video+=video_half;video_edge(); }
    else { next_audio+=audio_half;audio_edge(); }
  }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    require(argc>1,"usage: Vcartridge valid|erased|oversize [evidence.json]");
    const std::string mode=argv[1];
    require(mode=="valid" || mode=="erased" || mode=="oversize","unknown mode "+mode);
    // The image: magic, 24-bit length, version 1, then a byte pattern that
    // is not periodic in any power of two.
    std::vector<uint8_t> image(IMAGE_BYTES);
    uint32_t seed=0x2545f491u;
    for(auto &b:image) { seed=seed*1103515245u+12345u;b=uint8_t(seed>>16); }
    const uint32_t length=mode=="oversize" ? 0x400001u:IMAGE_BYTES;
    const uint8_t header[8]={'C','A','R','T',uint8_t(length),uint8_t(length>>8),uint8_t(length>>16),1};
    std::copy(header,header+8,image.begin());
    Machine m;
    if(mode!="erased") std::copy(image.begin(),image.end(),m.flash.data.begin()+FLASH_BASE);

    std::vector<uint8_t> expected={0xa0,0xa1};
    if(mode=="valid") {
      expected.insert(expected.end(),{0x81,uint8_t(IMAGE_BYTES),uint8_t(IMAGE_BYTES>>8),0,0xa2});
      uint8_t sum1=0,sum2=0;
      for(uint8_t b:image) { sum1+=b;sum2+=sum1; }
      expected.insert(expected.end(),{sum1,sum2});
      for(unsigned offset:{0u,4u,1001u,2046u,5000u}) for(unsigned i=0;i<3;++i) expected.push_back(image[offset+i]);
      for(unsigned i=0;i<3;++i) expected.push_back(image[3001+i]);
    } else expected.insert(expected.end(),{0x00,0,0,0,0x00});
    expected.push_back(0xd0);

    const uint64_t deadline=40000000;
    // Data bytes can take any value, so the run ends on the count of reports
    // (or a stop code at a position that holds no data), not on a marker.
    while(m.system_cycles<deadline && m.reports.size()<expected.size()) {
      m.step();
      if(m.reports.size()<=2 && !m.reports.empty() && m.reports.back()==0xe1) break;
    }
    for(uint64_t settle=m.system_cycles+64000;m.system_cycles<settle;) m.step();
    std::string got,want;
    for(uint8_t v:m.reports) got+=hex(v)+" ";
    for(uint8_t v:expected) want+=hex(v)+" ";
    require(m.reports==expected,"diagnostic sequence\n  got  "+got+"\n  want "+want);
    require(m.flash.transactions==1,"the loader selected the flash "+std::to_string(m.flash.transactions)+" times");
    require(m.flash.address-m.flash.bytes_sent==FLASH_BASE || m.flash.bytes_sent==0,"the read did not start at the cartridge offset");
    require(m.loaded_at!=0,"the loader never released the flash pins");
    if(mode=="valid") {
      require(m.flash.bytes_sent==(IMAGE_BYTES+3)/4*4,"the loader read "+std::to_string(m.flash.bytes_sent)+" bytes");
      for(uint32_t i=0;i<IMAGE_BYTES;++i) {
        const uint32_t word=m.memory.memory[(SDRAM_BASE+i)>>2];
        require(uint8_t(word>>((i&3)*8))==image[i],"SDRAM byte "+std::to_string(i)+" differs from the image");
      }
    } else require(m.flash.bytes_sent==(mode=="erased" ? 4u:8u),"the loader read past a rejected header");
    const double load_ms=double(m.loaded_at)/64000.0;
    const double stream_ms=double(m.stream_finished-m.stream_started)/64000.0;
    std::cout<<"PASS: "<<mode<<": 16 KB work RAM checked; ";
    if(mode=="valid")
      std::cout<<"a "<<IMAGE_BYTES<<"-byte cartridge loaded from flash into SDRAM in "<<load_ms
               <<" ms, streamed by the CPU at "<<unsigned(IMAGE_BYTES/stream_ms)<<" bytes/ms with matching sums, and six seeks (two of them back to back) read back the right bytes\n";
    else std::cout<<"no cartridge reported after "<<m.flash.bytes_sent<<" header bytes, and a seek never became ready\n";
    if(argc>2) {
      std::ofstream out(argv[2]);
      out<<"{\n  \"scope\": \"cartridge loader and CPU port on the whole enhanced system in digital simulation, with a command-level SPI flash model and the SDRAM pin model; no physical test\",\n"
         <<"  \"mode\": \""<<mode<<"\",\n  \"image_bytes\": "<<(mode=="valid" ? IMAGE_BYTES:0)
         <<",\n  \"flash_bytes_read\": "<<m.flash.bytes_sent<<",\n  \"load_finished_ms\": "<<load_ms
         <<",\n  \"cpu_stream_bytes_per_ms\": "<<(mode=="valid" ? unsigned(IMAGE_BYTES/stream_ms):0u)
         <<",\n  \"physical_testing\": false,\n  \"passed\": true\n}\n";
      require(bool(out),"could not record evidence");
    }
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
