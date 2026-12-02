// Component test for cb_sound against an independent statement of its rules.
#include "Vsound.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <iostream>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }

// Written from the register description, not from the RTL.
struct Model {
  struct Voice { unsigned step=0,left=0,right=0,phase=0,noise_state=1; bool gate=false,noise=false; };
  std::array<Voice,4> voice;
  unsigned staged=0,count=0;
  bool enable=false;
  int left=0,right=0;
  void clock(bool write,unsigned address,unsigned data) {
    int l=0,r=0;
    for(const Voice &v:voice) if(v.gate) {
      const bool high=v.noise ? v.noise_state&1:(v.phase>>20)&1;
      l+=(high ? 1:-1)*int(v.left*512); r+=(high ? 1:-1)*int(v.right*512);
    }
    left=enable ? l:0; right=enable ? r:0;
    if(++count==64) {
      count=0;
      for(Voice &v:voice) {
        const unsigned next=(v.phase+v.step)&0x1fffff;
        if(!(v.phase>>20) && (next>>20)) v.noise_state=((v.noise_state<<1)|(((v.noise_state>>14)^(v.noise_state>>13))&1))&0x7fff;
        v.phase=next;
      }
    }
    if(!write) return;
    if(address==2) enable=data&1;
    if(address>=16) {
      Voice &v=voice[(address-16)/4];
      switch(address%4) {
        case 0: staged=data; break;
        case 1: v.step=data*256+staged; break;
        case 2: v.left=data&15; v.right=data>>4; break;
        default: v.gate=data&1; v.noise=data&2; break;
      }
    }
  }
};

struct Bench {
  Vsound dut;
  Model model;
  uint64_t cycles=0;
  Bench() {
    dut.clk=0;dut.reset=1;dut.write=0;dut.write_address=0;dut.write_data=0;
    for(int i=0;i<4;++i) { dut.clk=!dut.clk;dut.eval(); }
    dut.reset=0;
  }
  void clock(bool write=false,unsigned address=0,unsigned data=0) {
    dut.write=write;dut.write_address=address;dut.write_data=data;
    dut.clk=1;dut.eval();dut.clk=0;dut.eval();
    model.clock(write,address,data);++cycles;
    require(int16_t(dut.left)==model.left && int16_t(dut.right)==model.right,
      "output differs from the model at cycle "+std::to_string(cycles)+": "+std::to_string(int16_t(dut.left))+"/"+
      std::to_string(int16_t(dut.right))+" expected "+std::to_string(model.left)+"/"+std::to_string(model.right));
    require(bool(dut.enable)==model.enable,"enable differs");
  }
  void set(unsigned v,unsigned step,unsigned volume,unsigned mode) {
    clock(true,16+4*v,step&255);clock(true,17+4*v,step>>8);clock(true,18+4*v,volume);clock(true,19+4*v,mode);
  }
};

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    {   // Exact pitch: step 0x0800 is 2^21/2048 = 1024 ticks = 65536 clocks per period.
      Bench b;b.clock(true,2,1);b.set(0,0x0800,0x0f,1);
      std::vector<uint64_t> rises;int previous=0;
      while(rises.size()<6) { b.clock();const int now=int16_t(b.dut.left);if(previous<0 && now>0) rises.push_back(b.cycles);previous=now; }
      for(size_t i=1;i<rises.size();++i) require(rises[i]-rises[i-1]==65536,"square period is not 65536 clocks");
      require(int16_t(b.dut.left)==7680 && b.dut.right==0,"full left volume is not 7680, or leaked right");
      // A low-byte write alone must not change the pitch.
      b.clock(true,16,0xff);
      const uint64_t start=b.cycles;previous=int16_t(b.dut.left);uint64_t first=0,second=0;
      while(!second) { b.clock();const int now=int16_t(b.dut.left);if(previous<0 && now>0) (first ? second:first)=b.cycles;previous=now; }
      require(second-first==65536 && first>start,"staged low byte changed the pitch before the high byte");
      b.clock(true,2,0);b.clock();
      require(b.dut.left==0 && b.dut.right==0,"disable did not silence the mix");
    }
    {   // Full scale: four voices at maximum stay inside 16 bits.
      Bench b;b.clock(true,2,1);
      for(unsigned v=0;v<4;++v) b.set(v,0,0xff,1);
      b.clock();b.clock();
      require(int16_t(b.dut.left)==-30720 && int16_t(b.dut.right)==-30720,"four full voices do not sum to -30720");
    }
    uint64_t noise_steps=0;
    {   // Noise: the whole sequence, checked for its maximal period.
      Bench b;b.clock(true,2,1);b.set(3,0xffff,0x10,3);
      b.clock();
      std::vector<bool> bits;bits.push_back(int16_t(b.dut.right)>0);
      unsigned state=1;
      // The phase top bit rises once per 2^21/65535 ticks, about 2048 clocks.
      while(bits.size()<32767*2+8) {
        const unsigned before=b.model.voice[3].noise_state;
        b.clock();
        if(b.model.voice[3].noise_state!=before) { b.clock();bits.push_back(int16_t(b.dut.right)>0); }
      }
      for(size_t i=0;i<bits.size();++i) {
        require(bits[i]==bool(state&1),"noise bit "+std::to_string(i)+" differs from x^15+x^14+1");
        state=((state<<1)|(((state>>14)^(state>>13))&1))&0x7fff;
        if(i && i<32767) require(state!=1 || i==32766,"noise sequence repeats early");
      }
      for(size_t i=0;i+32767<bits.size();++i) require(bits[i]==bits[i+32767],"noise period is not 32767");
      noise_steps=bits.size();
    }
    uint64_t random_cycles=0,writes=0;
    {   // Random register traffic at random times, every output compared.
      Bench b;std::mt19937 rng(0x5eed);
      for(unsigned n=0;n<3000000;++n) {
        const bool write=rng()%97==0;
        unsigned address=16+rng()%16;
        if(rng()%23==0) address=rng()%32;
        unsigned data=rng()&255;
        if(address%4==1 && rng()%3) data&=0x3f;
        if(address==2) data=rng()%5!=0;
        b.clock(write,address,data);writes+=write;
      }
      random_cycles=b.cycles;
    }
    if(argc>1) {
      FILE *out=fopen(argv[1],"w");require(out,"could not record evidence");
      fprintf(out,"{\n  \"scope\": \"cb_sound against an independent register-level model; digital simulation only\",\n"
        "  \"random_cycles_compared\": %llu,\n  \"random_register_writes\": %llu,\n  \"noise_steps_checked\": %llu,\n"
        "  \"noise_period\": 32767,\n  \"physical_testing\": false,\n  \"passed\": true\n}\n",
        (unsigned long long)random_cycles,(unsigned long long)writes,(unsigned long long)noise_steps);
      fclose(out);
    }
    std::cout<<"PASS: sound generator matches its model over "<<random_cycles<<" random cycles and "<<writes
             <<" writes; exact pitch, staged step, full scale and 32767-step noise\n";
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
