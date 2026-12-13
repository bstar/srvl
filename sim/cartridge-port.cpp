// Component test of cb_cartridge against a slow memory whose acceptance and
// response delays vary per request, so the CPU side meets every handshake
// state: a DATA read before READY, which must not step, seeks that land while
// a fetch is in flight, and a stream across word boundaries under random
// latency. The flash is the command-level model. The CPU clock is unrelated
// to clk: one CPU edge for every 8.3 clk edges.
// Usage: Vcartridge_port
#include "Vcartridge_port.h"
#include "verilated.h"
#include "spi-flash-model.hpp"
#include <cstdint>
#include <iostream>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }
constexpr uint32_t FLASH_BASE=0x100000,SDRAM_BASE=0x400000;
enum : uint8_t { STATUS=0,LOW=1,MIDDLE=2,HIGH=3,DATA=4,SIZE_LOW=5,SIZE_MIDDLE=6,SIZE_HIGH=7 };

struct Bench {
  Vcartridge_port dut;
  SpiFlash flash;
  std::vector<uint32_t> memory=std::vector<uint32_t>(2u<<20,0xdeadbeefu);
  std::mt19937 random{7};
  uint64_t time=0,next_clk=0,next_cpu=3;      // in tenths of a clk period
  // The memory: a request waits accept_delay edges for ready, then its
  // response comes response_delay edges after acceptance.
  int accept_wait=-1,response_wait=-1;
  unsigned accept_delay=0,response_delay=0,fetches=0;
  uint32_t pending_address=0;
  enum Speed { RANDOM,SLOWEST,FAST } speed=SLOWEST;
  Bench() {
    dut.clk=0;dut.cpu_clk=0;dut.reset=1;dut.cpu_reset=1;dut.initialized=0;dut.flash_miso=1;
    dut.bus_address=0;dut.bus_write_data=0;dut.bus_write=0;dut.bus_read=0;
    dut.memory_ready=0;dut.memory_response=0;dut.memory_read_data=0;dut.eval();
    for(int i=0;i<40;++i) clk_edge(),clk_edge();
    dut.reset=0;dut.cpu_reset=0;
  }
  void pick_delays() {
    accept_delay=speed==RANDOM ? random()%6:speed==SLOWEST ? 5:0;
    response_delay=speed==RANDOM ? 2+random()%60:speed==SLOWEST ? 120:4;
  }
  void clk_edge() {
    dut.clk=!dut.clk;
    if(!dut.clk) { dut.eval();return; }
    // Inputs for this edge were set after the previous one.
    const bool accepted=dut.memory_valid && dut.memory_ready;
    const bool write=dut.memory_write;
    const uint32_t address=dut.memory_address,data=dut.memory_data;
    const unsigned mask=dut.memory_mask;
    dut.eval();
    flash.edge(dut.flash_drive,dut.flash_clk,dut.flash_cs_n,dut.flash_mosi);
    dut.flash_miso=flash.miso;
    dut.memory_response=0;dut.memory_ready=0;
    if(accepted) {
      require((address&3)==0,"unaligned memory address");
      if(write) { require(mask==15,"partial cartridge write");memory[address>>2]=data; }
      else ++fetches;
      pending_address=address;response_wait=int(response_delay);accept_wait=-1;
    }
    if(response_wait>0) --response_wait;
    else if(response_wait==0) {
      dut.memory_response=1;dut.memory_read_data=memory[pending_address>>2];response_wait=-1;
    }
    if(dut.memory_valid && response_wait<0 && !accepted) {
      if(accept_wait<0) { pick_delays();accept_wait=int(accept_delay); }
      if(accept_wait==0) dut.memory_ready=1; else --accept_wait;
    }
    dut.eval();
  }
  // Runs both clocks until the next CPU rising edge, with the bus set up for
  // that edge. Returns the read data as the CPU would latch it.
  uint8_t cpu_cycle(uint8_t address,bool write,uint8_t data=0) {
    dut.bus_address=address;dut.bus_write=write;dut.bus_read=!write;dut.bus_write_data=data;
    for(;;) {
      if(next_clk<=next_cpu) { next_clk+=5;clk_edge(); }
      else {
        next_cpu+=42;
        if(dut.cpu_clk) { dut.cpu_clk=0;dut.eval();continue; }
        const uint8_t value=dut.bus_read_data;   // what the CPU latches at this edge
        dut.cpu_clk=1;dut.eval();
        dut.bus_write=0;dut.bus_read=0;dut.bus_address=0xff;
        return value;
      }
    }
  }
  uint8_t read(uint8_t address) { return cpu_cycle(address,false); }
  void write(uint8_t address,uint8_t value) { cpu_cycle(address,true,value); }
  void seek(uint32_t offset) { write(LOW,uint8_t(offset));write(MIDDLE,uint8_t(offset>>8));write(HIGH,uint8_t(offset>>16)); }
  void wait_ready() {
    for(unsigned i=0;!(read(STATUS)&0x80);++i) require(i<100000,"the port never became ready");
  }
  uint8_t next() { wait_ready();return read(DATA); }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    Bench b;
    std::vector<uint8_t> image(1037);
    uint32_t seed=0x1234567u;
    for(auto &x:image) { seed=seed*1664525u+1013904223u;x=uint8_t(seed>>24); }
    const uint8_t header[8]={'C','A','R','T',uint8_t(image.size()),uint8_t(image.size()>>8),0,1};
    std::copy(header,header+8,image.begin());
    std::copy(image.begin(),image.end(),b.flash.data.begin()+FLASH_BASE);

    for(int i=0;i<20;++i) require(b.read(STATUS)==0x40,"STATUS before the SDRAM is ready is not LOADING alone");
    b.dut.initialized=1;
    for(unsigned i=0;b.read(STATUS)&0x40;++i) require(i<1000000,"loading never finished");
    require(b.read(STATUS)==0x81,"a loaded cartridge is not PRESENT and READY");
    require(b.read(SIZE_LOW)==uint8_t(image.size()) && b.read(SIZE_MIDDLE)==uint8_t(image.size()>>8) && b.read(SIZE_HIGH)==0,"SIZE");
    for(uint32_t i=0;i<image.size();++i)
      require(uint8_t(b.memory[(SDRAM_BASE+i)>>2]>>((i&3)*8))==image[i],"SDRAM byte "+std::to_string(i));
    require(!b.dut.flash_drive && b.flash.transactions==1,"the flash pins were not released after one read");

    // With a memory slow enough that a fetch spans many CPU cycles, a DATA
    // read before READY returns without stepping.
    unsigned early_reads=0;
    for(uint32_t offset:{10u,401u,802u}) {
      b.seek(offset);
      require(!(b.read(STATUS)&0x80),"READY straight after a seek");
      b.read(DATA);++early_reads;
      for(unsigned i=0;i<3;++i) require(b.next()==image[offset+i],"bytes after an early DATA read at "+std::to_string(offset));
    }
    // Seeks that land while a fetch is in flight: only the last one counts.
    unsigned overlapped=0;
    for(uint32_t target:{77u,511u,1030u}) {
      b.seek(target+64);
      require(!(b.read(STATUS)&0x80),"READY straight after a seek");
      b.seek(target-5);b.seek(target);++overlapped;
      for(unsigned i=0;i+target<image.size() && i<6;++i) require(b.next()==image[target+i],"bytes after overlapping seeks to "+std::to_string(target));
    }
    // The whole image under random latency, then once more with a fast memory.
    for(auto speed:{Bench::RANDOM,Bench::FAST}) {
      b.speed=speed;b.seek(0);
      for(uint32_t i=0;i<image.size();++i) require(b.next()==image[i],"streamed byte "+std::to_string(i));
    }
    std::cout<<"PASS: cartridge port: "<<image.size()<<"-byte image loaded through a memory with random acceptance and response delays; "
             <<early_reads<<" DATA reads before READY did not step, "<<overlapped<<" seeks over a fetch in flight took the last offset, and "
             <<b.fetches<<" fetches streamed the image twice\n";
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
