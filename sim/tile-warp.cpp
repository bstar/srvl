// Component test for plane 0's perspective warp in cb_tile_planes. Parameter
// sets come from an independent floating-point cube (both modes, many angles)
// and from hand-made edge cases; every line of plane 0 and plane 1 is read
// through the line-stream interface at an irregular pace and compared with a
// model of the documented arithmetic. Addresses and layout are independent
// literals, not the generated ABI.
#include "Vtile_planes.h"
#include "verilated.h"
#include <array>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

static void require(bool ok,const std::string &why) { if(!ok) throw std::runtime_error(why); }

struct Span { bool on=false,half=false; int32_t n0=0,dn=0,d0=0,dd=0,k=0; };
struct Warp { bool on=true,rows=false; int origin=128; Span span[2]; };

struct Bench {
  Vtile_planes dut;
  std::vector<uint32_t> patterns=std::vector<uint32_t>(2048);
  std::vector<uint16_t> maps=std::vector<uint16_t>(4096);
  uint32_t random=0x2545f491;
  uint64_t cycles=0,longest_wait=0;
  unsigned next() { random=random*1664525u+1013904223u;return random>>8; }
  Bench() {
    dut.write_clk=0;dut.clk=0;dut.reset=1;dut.write_enable=0;dut.warp_write=0;dut.present=0;dut.warp_bank=0;
    dut.enable=0;dut.start=0;dut.take=0;dut.line=0;dut.scroll_x0=dut.scroll_x1=0;dut.scroll_y0=dut.scroll_y1=0;
    for(int i=0;i<4;++i) clock();
    dut.reset=0;
  }
  // Both clocks together: the RAMs are written and read on the same edge here.
  void clock() { dut.eval();dut.write_clk=1;dut.clk=1;dut.eval();dut.write_clk=0;dut.clk=0;dut.eval();++cycles; }
  void tile(unsigned address,uint32_t data) {
    dut.write_enable=1;dut.write_address=address;dut.write_data=data;clock();dut.write_enable=0;
    if(address<0x800) patterns[address]=data; else if(address>=0x1000) maps[address-0x1000]=uint16_t(data);
  }
  void parameter(unsigned bank,unsigned offset,uint8_t value) {
    dut.warp_write=1;dut.warp_address=uint8_t(bank*64+offset);dut.warp_data=value;clock();dut.warp_write=0;
  }
  void load(unsigned bank,const Warp &w) {
    for(unsigned i=0;i<64;++i) parameter(bank,i,uint8_t(next()));       // junk in the unused bytes
    parameter(bank,0,uint8_t((w.on?1:0)|(w.rows?2:0)|(next()&0xfc)));
    parameter(bank,1,uint8_t(w.origin));parameter(bank,2,uint8_t((w.origin>>8)&15));
    for(unsigned j=0;j<2;++j) {
      const Span &s=w.span[j];const unsigned base=8+24*j;
      parameter(bank,base,uint8_t((s.on?1:0)|(s.half?2:0)|(next()&0xfc)));
      const int32_t v[5]={s.n0,s.dn,s.d0,s.dd,s.k};
      for(unsigned f=0;f<5;++f) for(unsigned b=0;b<4;++b) parameter(bank,base+4+4*f+b,uint8_t(uint32_t(v[f])>>(8*b)));
    }
  }
  // Model of one plane-0 line: -1 transparent, else {bank,pixel}.
  int map_pixel(unsigned plane,unsigned mx,unsigned my) const {
    const uint16_t e=maps[plane*2048+(my/8)*64+mx/8];
    const unsigned row=(e&0x800) ? 7-my%8:my%8, column=(e&0x400) ? 7-mx%8:mx%8;
    const unsigned p=(patterns[(e&255)*8+row]>>(4*column))&15;
    return p ? int(((e>>12)<<4)|p):-1;
  }
  struct Entry { bool valid;unsigned half,u,w;uint32_t a; };
  static std::vector<Entry> table(const Warp &w) {
    // s runs along one axis; the texel offset is from the centre of the other.
    const unsigned count=w.rows ? 204:320,center=w.rows ? 160:102;
    int64_t num[2]={w.span[0].n0,w.span[1].n0},den[2]={w.span[0].d0,w.span[1].d0};
    std::vector<Entry> out;
    for(unsigned s=0;s<count;++s) {
      Entry e{false,0,0,0,0};
      for(unsigned j=0;j<2;++j) {
        const Span &p=w.span[j];
        if(!p.on || den[j]<=0 || num[j]<0 || num[j]>=den[j]*256) continue;
        e.half=p.half;e.u=unsigned(num[j]/den[j]);
        if(p.k<0) { e.valid=false;break; }
        e.w=int64_t(p.k)>=den[j]*65536 ? 0xffffu:unsigned(int64_t(p.k)/den[j]);
        e.valid=true;
        e.a=uint32_t(((uint32_t(w.origin)&0xfff)<<12)-center*e.w)&0xffffff;
        break;
      }
      out.push_back(e);
      // 32-bit registers wrap.
      for(unsigned j=0;j<2;++j) { num[j]=int32_t(uint32_t(num[j])+uint32_t(w.span[j].dn));den[j]=int32_t(uint32_t(den[j])+uint32_t(w.span[j].dd)); }
    }
    return out;
  }
  int warp_pixel(const std::vector<Entry> &t,bool rows,unsigned x,unsigned y) const {
    const Entry &e=t[rows ? y:x];
    if(!e.valid) return -1;
    const uint32_t texel=(e.a+(rows ? x:y)*e.w)&0xffffff;
    if(texel>=(1u<<20)) return -1;
    const unsigned c=(texel>>12)&255;
    return rows ? map_pixel(0,e.half*256+c,e.u):map_pixel(0,e.half*256+e.u,c);
  }
  // One frame: present, wait, then every line in order at an irregular pace.
  // Returns the number of opaque plane-0 pixels seen.
  unsigned frame(const Warp &w,unsigned bank,bool plane1,unsigned scroll_x1,unsigned scroll_y1,unsigned gap) {
    dut.warp_bank=bank;dut.enable=uint8_t(1|(plane1?2:0));dut.scroll_x1=scroll_x1;dut.scroll_y1=scroll_y1;
    dut.scroll_x0=next()&511;dut.scroll_y0=next()&255;               // ignored while the warp is on
    dut.present=1;clock();dut.present=0;
    for(unsigned i=0;i<gap;++i) clock();
    const auto t=table(w);
    unsigned opaque=0;
    for(unsigned y=0;y<204;++y) {
      dut.line=uint8_t(y);dut.start=1;clock();dut.start=0;
      uint64_t waited=0;
      for(unsigned x=0;x<320;++x) {
        unsigned guard=0;
        dut.eval();
        while(!dut.valid) { clock();++waited;require(++guard<4000,"line stream stalled at line "+std::to_string(y)); }
        if(x==0) longest_wait=std::max(longest_wait,waited);
        const int back=w.on ? warp_pixel(t,w.rows,x,y):-1;
        const int front=plane1 ? map_pixel(1,(x+scroll_x1)&511,(y+scroll_y1)&255):-1;
        require(dut.back==(back<0 ? 0u:unsigned(0x100|back)),"plane 0 differs at x="+std::to_string(x)+" y="+std::to_string(y)+
                ": "+std::to_string(dut.back)+" vs "+std::to_string(back));
        require(dut.front==(front<0 ? 0u:unsigned(0x100|front)),"plane 1 differs at x="+std::to_string(x)+" y="+std::to_string(y));
        opaque+=back>=0;
        dut.take=1;clock();dut.take=0;
        for(unsigned k=next()%4;k;--k) clock();
      }
    }
    require(!dut.warp_late,"warp reported a late line");
    return opaque;
  }
};

// The cube of scripts/make-cube.py, independently: a face segment from a to b
// (along, depth) gives the five span values, scaled to use 32 bits.
static Span face(double ax,double az,double bx,double bz,unsigned center,bool half) {
  const double f=512, sx=(bx-ax)/256, sz=(bz-az)/256;
  const double n0=-double(center)*az-f*ax, d0=f*sx+double(center)*sz, k=(az*sx-ax*sz)*4096, last=2.0*center;
  const double big=std::max({std::fabs(n0),std::fabs(n0+last*az),std::fabs(d0),std::fabs(d0-last*sz),std::fabs(k)});
  const double scale=double(1<<30)/big;
  Span s;s.on=(bx-ax)*az-(bz-az)*ax>1e-6;s.half=half;
  s.n0=int32_t(std::lround(n0*scale));s.dn=int32_t(std::lround(az*scale));s.d0=int32_t(std::lround(d0*scale));
  s.dd=int32_t(std::lround(-sz*scale));s.k=int32_t(std::lround(k*scale));
  return s;
}
static Warp cube(double angle,bool rows,double camera,int origin) {
  Warp w;w.rows=rows;w.origin=origin;
  const unsigned center=rows ? 102:160;
  const double c=std::cos(angle),s=std::sin(angle);
  auto turn=[&](double x,double z,double &ox,double &oz) { ox=x*c+z*s-camera;oz=-x*s+z*c+640; };
  double a0,a1,b0,b1;
  turn(-128,-128,a0,a1);turn(128,-128,b0,b1);w.span[0]=face(a0,a1,b0,b1,center,false);
  if(angle>=0) { turn(128,-128,a0,a1);turn(128,128,b0,b1); } else { turn(-128,128,a0,a1);turn(-128,-128,b0,b1); }
  w.span[1]=face(a0,a1,b0,b1,center,true);
  return w;
}

int main(int argc,char **argv) {
  try {
    Verilated::commandArgs(argc,argv);
    Bench b;
    // Patterns and both maps: random, with every flip and bank.
    for(unsigned i=0;i<2048;++i) b.tile(i,uint32_t(b.next())^(uint32_t(b.next())<<16));
    for(unsigned i=0;i<4096;++i) b.tile(0x1000+i,uint16_t(b.next()&0xfcff));
    std::vector<Warp> cases;
    for(double degrees:{0.0,3.0,17.0,30.0,45.0,62.0,89.0,-8.0,-45.0,-80.0}) {
      cases.push_back(cube(degrees*M_PI/180,false,0,128+int(degrees)));
      cases.push_back(cube(degrees*M_PI/180,true,26-degrees/2,128));
    }
    // Edge cases: span 1 alone and on the other half, a negative step, a
    // saturated w, a negative K, negative ORIGIN, and both spans off.
    {
      Warp w=cube(0.4,false,0,-40);std::swap(w.span[0],w.span[1]);w.span[1].on=false;cases.push_back(w);
      Warp v;v.origin=300;v.span[0]={true,true,320*1000*256,-1000*256,1000*256,0,1000*4096*8};cases.push_back(v);
      Warp x;x.span[0]={true,false,0,10,100,0,7000000};cases.push_back(x);
      Warp n;n.span[0]={true,false,0,1000,100000,0,-5};n.span[1]={true,true,0,1000,100000,0,4096*100000/2};cases.push_back(n);
      Warp off;off.span[0].on=false;off.span[1].on=false;cases.push_back(off);
      Warp r=cube(0.7,true,-26,2000);cases.push_back(r);
    }
    unsigned frames=0,opaque=0;
    for(unsigned i=0;i<cases.size();++i) {
      const unsigned bank=i&1;
      b.load(bank,cases[i]);
      opaque+=b.frame(cases[i],bank,i%3!=0,b.next()&511,b.next()&255,i==0 ? 40000:12000+b.next()%30000);
      ++frames;
    }
    require(opaque>200000,"too few opaque warp pixels: the cases draw almost nothing");
    // Warp off again: plane 0 scrolls as before.
    Warp plain;plain.on=false;b.load(0,plain);
    {
      b.dut.warp_bank=0;b.dut.enable=3;b.dut.scroll_x0=37;b.dut.scroll_y0=200;b.dut.scroll_x1=5;b.dut.scroll_y1=9;
      b.dut.present=1;b.clock();b.dut.present=0;for(int i=0;i<1000;++i) b.clock();
      for(unsigned y=0;y<204;y+=7) {
        b.dut.line=uint8_t(y);b.dut.start=1;b.clock();b.dut.start=0;
        for(unsigned x=0;x<320;++x) {
          b.dut.eval();while(!b.dut.valid) b.clock();
          const int back=b.map_pixel(0,(x+37)&511,(y+200)&255),front=b.map_pixel(1,(x+5)&511,(y+9)&255);
          require(b.dut.back==(back<0 ? 0u:unsigned(0x100|back)) && b.dut.front==(front<0 ? 0u:unsigned(0x100|front)),"plain planes differ after the warp");
          b.dut.take=1;b.clock();b.dut.take=0;
        }
      }
      ++frames;
    }
    // A line started while the table is being rebuilt is reported.
    b.load(1,cases[3]);
    b.dut.warp_bank=1;b.dut.present=1;b.clock();b.dut.present=0;for(int i=0;i<200;++i) b.clock();
    b.dut.line=0;b.dut.start=1;b.clock();b.dut.start=0;
    require(b.dut.warp_late,"a line started during the table build was not reported");
    if(argc>1) std::cout<<"cycles "<<b.cycles<<"\n";
    std::cout<<"PASS: perspective warp matches the model on "<<frames<<" frames ("<<cases.size()<<" parameter sets, both modes, both banks), "
             <<opaque<<" opaque warp pixels, plane 1 unchanged beside it; longest wait for a line's first pixel "<<b.longest_wait
             <<" clocks; a late line is reported\n";
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
