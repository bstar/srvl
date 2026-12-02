// Component test for the bench serial pad: bytes become button states.
#include "Vserial_pad.h"
#include "verilated.h"
#include <iostream>
#include <stdexcept>
#include <string>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }
static const unsigned BIT=139;        // 64 MHz / 460800 baud, rounded as a host would not be

struct Bench {
  Vserial_pad dut;
  Bench() { dut.clk=0;dut.reset=1;dut.rx=1;for(int i=0;i<8;++i) clock();dut.reset=0; }
  void clock() { dut.clk=1;dut.eval();dut.clk=0;dut.eval(); }
  void hold(bool level,unsigned clocks) { dut.rx=level;for(unsigned i=0;i<clocks;++i) clock(); }
  void send(unsigned byte,unsigned bit_clocks,bool good_stop=true) {
    hold(false,bit_clocks);
    for(int i=0;i<8;++i) hold((byte>>i)&1,bit_clocks);
    hold(good_stop,bit_clocks);hold(true,bit_clocks);
  }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    Bench b;
    require(b.dut.buttons==0 && !b.dut.seen && !b.dut.error,"pad not idle after reset");
    unsigned bytes=0;
    // Nominal rate and 2% either side.
    for(unsigned bit:{BIT,BIT-3,BIT+3}) for(unsigned value:{0x01u,0x80u,0x55u,0xaau,0xffu,0x00u,0x31u}) {
      b.send(value,bit);++bytes;
      require(b.dut.buttons==value && b.dut.seen && !b.dut.error,"byte "+std::to_string(value)+" was not taken as the button state");
    }
    b.send(0x3c,BIT);
    b.send(0x7e,BIT,false);
    require(b.dut.buttons==0 && b.dut.error,"framing error did not release the buttons");
    b.hold(true,4*BIT);
    b.send(0x12,BIT);
    require(b.dut.buttons==0x12 && b.dut.error,"pad did not recover after a framing error");
    std::cout<<"PASS: serial pad, "<<bytes<<" states at three bit rates, framing error releases the buttons\n";
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
