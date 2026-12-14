// SPDX-License-Identifier: GPL-2.0-or-later
// Instruction-level R65C02 for the fast console model (sim/fast). It counts
// cycles per instruction from the published 65C02 timings, including the page
// crossing and decimal-mode extra cycles, and implements the Rockwell bit
// instructions (RMB, SMB, BBR, BBS). Bus accesses go through a Bus with
// read(address) and write(address, value); dummy reads are not modelled.
// The pinned HDL core stays the authority: the fast-model check runs the same
// ROM on both and compares what they show.
#pragma once
#include <cstdint>

template<typename Bus> struct Cpu65C02 {
  Bus &bus;
  uint16_t pc=0; uint8_t a=0,x=0,y=0,s=0xfd;
  bool n=false,v=false,d=false,i=true,z=false,c=false;
  bool stopped=false,waiting=false;
  uint64_t cycles=0;
  explicit Cpu65C02(Bus &b):bus(b) {}

  uint8_t rd(uint16_t address) { return bus.read(address); }
  void wr(uint16_t address,uint8_t value) { bus.write(address,value); }
  uint16_t rd16(uint16_t address) { return uint16_t(rd(address)|rd(uint16_t(address+1))<<8); }
  uint16_t rd16zp(uint8_t address) { return uint16_t(rd(address)|rd(uint8_t(address+1))<<8); }
  uint8_t fetch() { return rd(pc++); }
  uint16_t fetch16() { uint16_t v=rd16(pc);pc+=2;return v; }
  void push(uint8_t v) { wr(uint16_t(0x100|s),v);--s; }
  uint8_t pull() { ++s;return rd(uint16_t(0x100|s)); }
  uint8_t status(bool brk) const {
    return uint8_t(n<<7|v<<6|1<<5|brk<<4|d<<3|i<<2|z<<1|int(c));
  }
  void set_status(uint8_t p) { n=p&0x80;v=p&0x40;d=p&8;i=p&4;z=p&2;c=p&1; }
  uint8_t nz(uint8_t value) { n=value&0x80;z=value==0;return value; }

  void reset() {
    s=0xfd;i=true;d=false;stopped=waiting=false;
    pc=rd16(0xfffc);cycles+=7;
  }
  void irq() {
    waiting=false;
    if(i) return;
    push(uint8_t(pc>>8));push(uint8_t(pc));push(status(false));
    i=true;d=false;pc=rd16(0xfffe);cycles+=7;
  }

  // Addressing: each returns the effective address and adds page penalties.
  unsigned extra=0;
  uint16_t zp() { return fetch(); }
  uint16_t zpx() { return uint8_t(fetch()+x); }
  uint16_t zpy() { return uint8_t(fetch()+y); }
  uint16_t ab() { return fetch16(); }
  uint16_t abx(bool penalty) { uint16_t base=fetch16(),e=uint16_t(base+x);if(penalty && (base^e)&0xff00) extra=1;return e; }
  uint16_t aby(bool penalty) { uint16_t base=fetch16(),e=uint16_t(base+y);if(penalty && (base^e)&0xff00) extra=1;return e; }
  uint16_t izx() { return rd16zp(uint8_t(fetch()+x)); }
  uint16_t izy(bool penalty) { uint16_t base=rd16zp(fetch()),e=uint16_t(base+y);if(penalty && (base^e)&0xff00) extra=1;return e; }
  uint16_t izp() { return rd16zp(fetch()); }

  void adc(uint8_t m) {
    if(!d) {
      const unsigned sum=a+m+c;
      v=~(a^m)&(a^sum)&0x80;c=sum>0xff;a=nz(uint8_t(sum));
    } else {
      unsigned lo=(a&15)+(m&15)+c;
      unsigned hi=(a>>4)+(m>>4);
      if(lo>9) { lo+=6;++hi; }
      const unsigned binary=a+m+c;
      v=~(a^m)&(a^binary)&0x80;
      if(hi>9) hi+=6;
      c=hi>15;a=nz(uint8_t((hi<<4)|(lo&15)));extra+=1;
    }
  }
  void sbc(uint8_t m) {
    if(!d) { adc(uint8_t(~m));return; }
    const int binary=a-m-(c?0:1);
    v=(a^m)&(a^binary)&0x80;
    int lo=(a&15)-(m&15)-(c?0:1),hi=(a>>4)-(m>>4);
    if(lo<0) { lo-=6;--hi; }
    if(hi<0) hi-=6;
    c=binary>=0;a=nz(uint8_t(((hi&15)<<4)|(lo&15)));extra+=1;
  }
  void cmp(uint8_t r,uint8_t m) { c=r>=m;nz(uint8_t(r-m)); }
  uint8_t asl(uint8_t m) { c=m&0x80;return nz(uint8_t(m<<1)); }
  uint8_t lsr(uint8_t m) { c=m&1;return nz(uint8_t(m>>1)); }
  uint8_t rol(uint8_t m) { const bool o=c;c=m&0x80;return nz(uint8_t(m<<1|int(o))); }
  uint8_t ror(uint8_t m) { const bool o=c;c=m&1;return nz(uint8_t(m>>1|(o?0x80:0))); }
  void bit(uint8_t m,bool immediate) { z=(a&m)==0;if(!immediate) { n=m&0x80;v=m&0x40; } }
  void branch(bool taken) {
    const int8_t offset=int8_t(fetch());
    if(!taken) return;
    const uint16_t target=uint16_t(pc+offset);
    extra+=1+((target^pc)&0xff00 ? 1:0);pc=target;
  }
  template<typename F> void rmw(uint16_t address,F f) { wr(address,f(rd(address))); }

  // One instruction; returns its cycles.
  unsigned step() {
    if(stopped || waiting) { cycles+=1;return 1; }
    extra=0;
    const uint8_t op=fetch();
    unsigned base=CYCLES[op];
    switch(op) {
      // Loads and stores.
      case 0xa9: a=nz(fetch());break;
      case 0xa5: a=nz(rd(zp()));break;
      case 0xb5: a=nz(rd(zpx()));break;
      case 0xad: a=nz(rd(ab()));break;
      case 0xbd: a=nz(rd(abx(true)));break;
      case 0xb9: a=nz(rd(aby(true)));break;
      case 0xa1: a=nz(rd(izx()));break;
      case 0xb1: a=nz(rd(izy(true)));break;
      case 0xb2: a=nz(rd(izp()));break;
      case 0xa2: x=nz(fetch());break;
      case 0xa6: x=nz(rd(zp()));break;
      case 0xb6: x=nz(rd(zpy()));break;
      case 0xae: x=nz(rd(ab()));break;
      case 0xbe: x=nz(rd(aby(true)));break;
      case 0xa0: y=nz(fetch());break;
      case 0xa4: y=nz(rd(zp()));break;
      case 0xb4: y=nz(rd(zpx()));break;
      case 0xac: y=nz(rd(ab()));break;
      case 0xbc: y=nz(rd(abx(true)));break;
      case 0x85: wr(zp(),a);break;
      case 0x95: wr(zpx(),a);break;
      case 0x8d: wr(ab(),a);break;
      case 0x9d: wr(abx(false),a);break;
      case 0x99: wr(aby(false),a);break;
      case 0x81: wr(izx(),a);break;
      case 0x91: wr(izy(false),a);break;
      case 0x92: wr(izp(),a);break;
      case 0x86: wr(zp(),x);break;
      case 0x96: wr(zpy(),x);break;
      case 0x8e: wr(ab(),x);break;
      case 0x84: wr(zp(),y);break;
      case 0x94: wr(zpx(),y);break;
      case 0x8c: wr(ab(),y);break;
      case 0x64: wr(zp(),0);break;
      case 0x74: wr(zpx(),0);break;
      case 0x9c: wr(ab(),0);break;
      case 0x9e: wr(abx(false),0);break;
      // Transfers and stack.
      case 0xaa: x=nz(a);break;
      case 0xa8: y=nz(a);break;
      case 0x8a: a=nz(x);break;
      case 0x98: a=nz(y);break;
      case 0xba: x=nz(s);break;
      case 0x9a: s=x;break;
      case 0x48: push(a);break;
      case 0xda: push(x);break;
      case 0x5a: push(y);break;
      case 0x08: push(status(true));break;
      case 0x68: a=nz(pull());break;
      case 0xfa: x=nz(pull());break;
      case 0x7a: y=nz(pull());break;
      case 0x28: set_status(pull());break;
      // Arithmetic and logic.
#define GROUP(o_imm,o_zp,o_zpx,o_ab,o_abx,o_aby,o_izx,o_izy,o_izp,ACTION) \
      case o_imm: { uint8_t m=fetch();ACTION;break; } \
      case o_zp: { uint8_t m=rd(zp());ACTION;break; } \
      case o_zpx: { uint8_t m=rd(zpx());ACTION;break; } \
      case o_ab: { uint8_t m=rd(ab());ACTION;break; } \
      case o_abx: { uint8_t m=rd(abx(true));ACTION;break; } \
      case o_aby: { uint8_t m=rd(aby(true));ACTION;break; } \
      case o_izx: { uint8_t m=rd(izx());ACTION;break; } \
      case o_izy: { uint8_t m=rd(izy(true));ACTION;break; } \
      case o_izp: { uint8_t m=rd(izp());ACTION;break; }
      GROUP(0x69,0x65,0x75,0x6d,0x7d,0x79,0x61,0x71,0x72,adc(m))
      GROUP(0xe9,0xe5,0xf5,0xed,0xfd,0xf9,0xe1,0xf1,0xf2,sbc(m))
      GROUP(0x29,0x25,0x35,0x2d,0x3d,0x39,0x21,0x31,0x32,a=nz(a&m))
      GROUP(0x09,0x05,0x15,0x0d,0x1d,0x19,0x01,0x11,0x12,a=nz(a|m))
      GROUP(0x49,0x45,0x55,0x4d,0x5d,0x59,0x41,0x51,0x52,a=nz(a^m))
      GROUP(0xc9,0xc5,0xd5,0xcd,0xdd,0xd9,0xc1,0xd1,0xd2,cmp(a,m))
#undef GROUP
      case 0xe0: cmp(x,fetch());break;
      case 0xe4: cmp(x,rd(zp()));break;
      case 0xec: cmp(x,rd(ab()));break;
      case 0xc0: cmp(y,fetch());break;
      case 0xc4: cmp(y,rd(zp()));break;
      case 0xcc: cmp(y,rd(ab()));break;
      case 0x89: bit(fetch(),true);break;
      case 0x24: bit(rd(zp()),false);break;
      case 0x34: bit(rd(zpx()),false);break;
      case 0x2c: bit(rd(ab()),false);break;
      case 0x3c: bit(rd(abx(true)),false);break;
      case 0x04: { uint16_t e=zp();uint8_t m=rd(e);z=(a&m)==0;wr(e,uint8_t(m|a));break; }  // TSB
      case 0x0c: { uint16_t e=ab();uint8_t m=rd(e);z=(a&m)==0;wr(e,uint8_t(m|a));break; }
      case 0x14: { uint16_t e=zp();uint8_t m=rd(e);z=(a&m)==0;wr(e,uint8_t(m&~a));break; } // TRB
      case 0x1c: { uint16_t e=ab();uint8_t m=rd(e);z=(a&m)==0;wr(e,uint8_t(m&~a));break; }
      // Shifts, increments.
#define SHIFT(o_acc,o_zp,o_zpx,o_ab,o_abx,F) \
      case o_acc: a=F(a);break; \
      case o_zp: { uint16_t e=zp();rmw(e,[&](uint8_t m){return F(m);});break; } \
      case o_zpx: { uint16_t e=zpx();rmw(e,[&](uint8_t m){return F(m);});break; } \
      case o_ab: { uint16_t e=ab();rmw(e,[&](uint8_t m){return F(m);});break; } \
      case o_abx: { uint16_t e=abx(true);rmw(e,[&](uint8_t m){return F(m);});break; }
      SHIFT(0x0a,0x06,0x16,0x0e,0x1e,asl)
      SHIFT(0x4a,0x46,0x56,0x4e,0x5e,lsr)
      SHIFT(0x2a,0x26,0x36,0x2e,0x3e,rol)
      SHIFT(0x6a,0x66,0x76,0x6e,0x7e,ror)
#undef SHIFT
      case 0x1a: a=nz(uint8_t(a+1));break;
      case 0x3a: a=nz(uint8_t(a-1));break;
      case 0xe6: { uint16_t e=zp();rmw(e,[&](uint8_t m){return nz(uint8_t(m+1));});break; }
      case 0xf6: { uint16_t e=zpx();rmw(e,[&](uint8_t m){return nz(uint8_t(m+1));});break; }
      case 0xee: { uint16_t e=ab();rmw(e,[&](uint8_t m){return nz(uint8_t(m+1));});break; }
      case 0xfe: { uint16_t e=abx(false);rmw(e,[&](uint8_t m){return nz(uint8_t(m+1));});break; }
      case 0xc6: { uint16_t e=zp();rmw(e,[&](uint8_t m){return nz(uint8_t(m-1));});break; }
      case 0xd6: { uint16_t e=zpx();rmw(e,[&](uint8_t m){return nz(uint8_t(m-1));});break; }
      case 0xce: { uint16_t e=ab();rmw(e,[&](uint8_t m){return nz(uint8_t(m-1));});break; }
      case 0xde: { uint16_t e=abx(false);rmw(e,[&](uint8_t m){return nz(uint8_t(m-1));});break; }
      case 0xe8: x=nz(uint8_t(x+1));break;
      case 0xca: x=nz(uint8_t(x-1));break;
      case 0xc8: y=nz(uint8_t(y+1));break;
      case 0x88: y=nz(uint8_t(y-1));break;
      // Flags.
      case 0x18: c=false;break;
      case 0x38: c=true;break;
      case 0x58: i=false;break;
      case 0x78: i=true;break;
      case 0xb8: v=false;break;
      case 0xd8: d=false;break;
      case 0xf8: d=true;break;
      // Control flow.
      case 0x4c: pc=fetch16();break;
      case 0x6c: pc=rd16(fetch16());break;
      case 0x7c: pc=rd16(uint16_t(fetch16()+x));break;
      case 0x20: { uint16_t target=fetch16();uint16_t back=uint16_t(pc-1);push(uint8_t(back>>8));push(uint8_t(back));pc=target;break; }
      case 0x60: { uint16_t lo=pull();uint16_t hi=pull();pc=uint16_t((hi<<8|lo)+1);break; }
      case 0x40: { set_status(pull());uint16_t lo=pull();uint16_t hi=pull();pc=uint16_t(hi<<8|lo);break; }
      case 0x00: {
        ++pc;push(uint8_t(pc>>8));push(uint8_t(pc));push(status(true));
        i=true;d=false;pc=rd16(0xfffe);break;
      }
      case 0x10: branch(!n);break;
      case 0x30: branch(n);break;
      case 0x50: branch(!v);break;
      case 0x70: branch(v);break;
      case 0x90: branch(!c);break;
      case 0xb0: branch(c);break;
      case 0xd0: branch(!z);break;
      case 0xf0: branch(z);break;
      case 0x80: branch(true);break;
      case 0xcb: waiting=true;break;
      case 0xdb: stopped=true;break;
      default:
        if((op&0x0f)==0x07) {            // RMB/SMB
          const uint16_t e=zp();const uint8_t mask=uint8_t(1<<((op>>4)&7));
          rmw(e,[&](uint8_t m){ return op&0x80 ? uint8_t(m|mask):uint8_t(m&~mask); });
        } else if((op&0x0f)==0x0f) {     // BBR/BBS
          const uint8_t m=rd(zp());const bool set=m&(1<<((op>>4)&7));
          branch(op&0x80 ? set:!set);
        } else {                          // the 65C02's reserved codes are NOPs of fixed length
          pc=uint16_t(pc+LENGTH[op]-1);
        }
    }
    const unsigned spent=base+extra;cycles+=spent;return spent;
  }

  static constexpr uint8_t CYCLES[256]={
    7,6,2,1,5,3,5,5,3,2,2,1,6,4,6,5, 2,5,5,1,5,4,6,5,2,4,2,1,6,4,6,5,
    6,6,2,1,3,3,5,5,4,2,2,1,4,4,6,5, 2,5,5,1,4,4,6,5,2,4,2,1,4,4,6,5,
    6,6,2,1,3,3,5,5,3,2,2,1,3,4,6,5, 2,5,5,1,4,4,6,5,2,4,3,1,8,4,6,5,
    6,6,2,1,3,3,5,5,4,2,2,1,6,4,6,5, 2,5,5,1,4,4,6,5,2,4,4,1,6,4,6,5,
    2,6,2,1,3,3,3,5,2,2,2,1,4,4,4,5, 2,6,5,1,4,4,4,5,2,5,2,1,4,5,5,5,
    2,6,2,1,3,3,3,5,2,2,2,1,4,4,4,5, 2,5,5,1,4,4,4,5,2,4,2,1,4,4,4,5,
    2,6,2,1,3,3,5,5,2,2,2,3,4,4,6,5, 2,5,5,1,4,4,6,5,2,4,3,3,4,4,7,5,
    2,6,2,1,3,3,5,5,2,2,2,1,4,4,6,5, 2,5,5,1,4,4,6,5,2,4,4,1,4,4,7,5};
  static constexpr uint8_t LENGTH[256]={
    1,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    3,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    1,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    1,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    2,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    2,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    2,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3,
    2,2,2,1,2,2,2,2,1,2,1,1,3,3,3,3, 2,2,2,1,2,2,2,2,1,3,1,1,3,3,3,3};
};
