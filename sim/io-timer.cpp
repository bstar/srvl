// Component test for the two millisecond stopwatches in the I/O port. An
// independent model is stepped beside the hardware and every register of both
// timers is read back on every clock. Addresses are independent literals.
#include "Vio_port.h"
#include "verilated.h"
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }
static const unsigned LIMIT=5999999;

struct Stopwatch {
  bool run=false;
  uint32_t divider=0,count=0,held=0;
  void tick(unsigned divide) {
    if(!run || count>=LIMIT) return;
    if(++divider==divide) { divider=0;++count; }
  }
};

struct Bench {
  Vio_port dut;
  Stopwatch model[2];
  const unsigned divide;
  uint64_t cycles=0,reads=0;
  uint32_t random=0x1badcafe;
  explicit Bench(unsigned d):divide(d) {
    dut.cpu_clk=0;dut.clk=0;dut.reset=1;dut.cpu_reset=1;dut.bus_write=0;dut.bus_address=0;dut.bus_write_data=0;
    dut.buttons=0;dut.audio_ready=0;dut.audio_underrun=0;
    for(int i=0;i<4;++i) { dut.cpu_clk=1;dut.clk=1;dut.eval();dut.cpu_clk=0;dut.clk=0;dut.eval(); }
    dut.reset=0;dut.cpu_reset=0;
  }
  unsigned next() { random=random*1664525u+1013904223u;return random>>8; }
  unsigned read(unsigned address) { dut.bus_write=0;dut.bus_address=uint8_t(address);dut.eval();++reads;return dut.bus_read_data; }
  void compare() {
    for(unsigned t=0;t<2;++t) {
      const unsigned base=0x20+4*t;
      require(read(base)==unsigned(model[t].run),"run bit differs from the model");
      require(read(base+1)==(model[t].held&255) && read(base+2)==((model[t].held>>8)&255) && read(base+3)==(model[t].held>>16),
              "held count differs from the model at cycle "+std::to_string(cycles));
    }
  }
  // One CPU clock, with an optional write. A write wins over a tick.
  void clock(int address=-1,unsigned data=0) {
    for(auto &m:model) m.tick(divide);
    if(address>=0x20 && address<0x28) {
      Stopwatch &m=model[(address>>2)&1];
      if((address&3)==0) { m.run=data&1;if(data&2) { m.divider=0;m.count=0;m.held=0; } }
      // A latch takes the count as it stood before this clock's tick.
      if((address&3)==1) m.held=count_before[(address>>2)&1];
    }
    dut.bus_write=address>=0;dut.bus_address=uint8_t(address>=0 ? address:0);dut.bus_write_data=uint8_t(data);
    dut.eval();dut.cpu_clk=1;dut.clk=1;dut.eval();dut.cpu_clk=0;dut.clk=0;dut.bus_write=0;dut.eval();
    require(!dut.sound_write || allow_sound,"a timer write reached the sound generator");
    for(unsigned t=0;t<2;++t) count_before[t]=model[t].count;
    ++cycles;
  }
  uint32_t count_before[2]={0,0};
  bool allow_sound=false;
  uint32_t latch(unsigned t) { clock(int(0x21+4*t));compare();return model[t].held; }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    const unsigned divide=argc>1 ? unsigned(std::stoul(argv[1])):8000;
    Bench b(divide);
    b.compare();
    // Rate: a started stopwatch reads N after N*divide clocks, and one more
    // a clock later. The other one stays at zero.
    b.clock(0x20,1);
    for(unsigned i=0;i<5*divide-1;++i) b.clock();
    require(b.latch(0)==4,"count was not 4 just before five periods");
    require(b.latch(0)==5,"count was not 5 after five periods");
    require(b.latch(1)==0,"the stopped timer counted");
    // Stop holds the count, and a resumed stopwatch keeps its place within
    // the millisecond: one more period gives exactly one more count.
    b.clock(0x20,0);
    const uint32_t stopped=b.latch(0);
    for(unsigned i=0;i<3*divide;++i) b.clock();
    require(b.latch(0)==stopped,"a stopped timer counted");
    b.clock(0x20,1);
    for(unsigned i=0;i<divide;++i) b.clock();
    require(b.latch(0)==stopped+1,"a resumed timer lost its place within the millisecond");
    // Reading does not latch: the held value stays until the next LOW write.
    for(unsigned i=0;i<2*divide;++i) { b.clock();b.compare(); }
    require(b.model[0].held==stopped+1 && b.model[0].count==stopped+3,"reads disturbed the held count");
    // Reset clears count and held value, with or without the run bit.
    b.clock(0x20,3);b.compare();
    require(b.model[0].count==0 && b.model[0].held==0 && b.model[0].run,"reset with run did not clear and keep running");
    // Random writes to both stopwatches and the rest of the page.
    unsigned writes=0;
    const uint64_t random_clocks=uint64_t(divide)*(divide<100 ? 200000u:400u);
    while(b.cycles<random_clocks) {
      const unsigned r=b.next();
      if((r&15)<3) {
        const unsigned kind=(r>>4)&7;
        int address;
        unsigned data=(r>>8)&255;
        if(kind<3) { address=0x20+4*int((r>>16)&1);data&=((r>>20)&7) ? 1:3; }      // control, reset one time in eight
        else if(kind<6) address=0x21+4*int((r>>16)&1);                           // latch
        else if(kind==6) address=0x22+int((r>>16)&1)+4*int((r>>17)&1);           // read-only bytes: no effect
        else { address=0x10+int((r>>16)&15);b.allow_sound=true; }                // a voice register
        b.clock(address,data);++writes;
        // Stores are at least three CPU clocks apart on the real bus.
        b.clock();b.clock();
      } else b.clock();
      b.compare();
    }
    // Saturation at 99:59.999 needs a short divider to be reached.
    bool saturated=false;
    if(divide<100) {
      b.clock(0x24,3);
      for(uint64_t i=0;i<uint64_t(divide)*(LIMIT+50);++i) b.clock();
      require(b.latch(1)==LIMIT,"timer did not stop at 5,999,999");
      for(unsigned i=0;i<10*divide;++i) b.clock();
      require(b.latch(1)==LIMIT,"timer moved after saturating");
      b.clock(0x24,3);
      for(unsigned i=0;i<divide;++i) b.clock();
      require(b.latch(1)==1,"timer did not restart after saturating");
      saturated=true;
    }
    std::cout<<"PASS: stopwatches at "<<divide<<" clocks per millisecond, "<<b.cycles<<" clocks, "<<writes<<" random writes, "
             <<b.reads<<" register reads equal to the model"<<(saturated ? ", saturation at 5,999,999 and restart":"")<<"\n";
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
