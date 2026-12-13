// A serial NOR flash at its pins, as far as the cartridge loader uses one:
// the plain read command (03h) in SPI mode 0. Bits are taken on the rising
// edge of the clock and data is shifted out, most significant bit first, on
// the falling edge after the 32nd command bit. A pin the FPGA does not drive
// floats high on its pull-up, and MISO floats high while the chip is not
// selected. Any other command, or a clock that is not low as the chip is
// selected, is an error.
#pragma once
#include <cstdint>
#include <stdexcept>
#include <string>
#include <vector>

struct SpiFlash {
  std::vector<uint8_t> data=std::vector<uint8_t>(8u<<20,0xff);  // erased
  bool selected=false,previous_clock=false,miso=true;
  unsigned command_bits=0,transactions=0;
  uint32_t command=0,address=0;
  uint64_t bytes_sent=0;
  int bit=-1;
  uint8_t current=0;
  // Pins as the FPGA leaves them after one system clock edge.
  void edge(bool drive,bool clock,bool cs_n,bool mosi) {
    if(!drive) { clock=true;cs_n=true;mosi=true; }
    if(cs_n) { selected=false;miso=true;previous_clock=clock;return; }
    if(!selected) {
      if(clock) throw std::runtime_error("flash selected with the clock high (not SPI mode 0)");
      selected=true;command_bits=0;command=0;bit=-1;++transactions;
    }
    if(clock && !previous_clock && command_bits<32) {
      command=(command<<1)|(mosi ? 1u:0u);
      if(++command_bits==32) {
        if((command>>24)!=0x03) throw std::runtime_error("flash command "+std::to_string(command>>24)+" is not a read");
        address=command&0xffffffu;
      }
    } else if(!clock && previous_clock && command_bits==32) {
      if(bit<0) { current=data[address++&(data.size()-1)];bit=7;++bytes_sent; }
      miso=(current>>bit)&1;--bit;
    }
    previous_clock=clock;
  }
};
