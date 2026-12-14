// SPDX-License-Identifier: GPL-2.0-or-later
// Front end for the fast console model (console.hpp).
//
//   cubeplay ROM.bin [--cart IMAGE] [--scale N] [--view whole|fit|stretch]
//       Plays in a window: arrows or WASD move, Z/Space is A, X is B,
//       Enter is Start, Backspace is Select; P pauses, R resets, F10 cycles
//       the view, F11 is fullscreen, F12 saves a screenshot
//       (cubeplay-NNNN.ppm), Escape quits. Views: whole-number scaling with
//       borders (the default), the largest fit that keeps the picture's
//       shape, or stretched over the whole window. Every view samples
//       nearest pixels and never smooths.
//   cubeplay ROM.bin [--cart IMAGE] --headless FRAMES [--input SCRIPT]
//            [--raw FRAMES.raw] [--ppm DIR] [--trace DIAGNOSTIC.txt]
//       Runs without a window. SCRIPT lines are "FRAME BUTTONS" (hex buttons
//       held from that frame on); # starts a comment. FRAMES.raw receives every
//       picture as 320 x 204 RGB444 words; --ppm writes each distinct picture.
//       Exits 1 if the ROM reports $EF on the diagnostic port or breaks a
//       hardware rule.
#include "console.hpp"
#include <SDL.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>

static std::vector<uint8_t> load_file(const std::string &path) {
  std::ifstream f(path,std::ios::binary);
  if(!f) throw std::runtime_error("cannot read "+path);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(f),{});
}
static void write_ppm(const std::string &path,const std::vector<uint16_t> &picture) {
  std::ofstream f(path,std::ios::binary);
  f<<"P6\n"<<Console::WIDTH<<" "<<Console::HEIGHT<<"\n255\n";
  for(uint16_t p:picture) {
    const char rgb[3]={char(((p>>8)&15)*17),char(((p>>4)&15)*17),char((p&15)*17)};
    f.write(rgb,3);
  }
}

int main(int argc,char **argv) {
  try {
    if(argc<2) throw std::runtime_error("usage: cubeplay ROM.bin [--cart IMAGE] [--headless FRAMES ...]");
    std::string rom_path=argv[1],cart_path,input_path,raw_path,ppm_dir,trace_path;
    long headless=-1;int scale=3,view=0;
    const char *const views[]={"whole","fit","stretch"};
    for(int i=2;i<argc;++i) {
      const std::string a=argv[i];
      auto next=[&]() -> std::string { if(i+1>=argc) throw std::runtime_error(a+" needs a value");return argv[++i]; };
      if(a=="--cart") cart_path=next();
      else if(a=="--headless") headless=std::stol(next());
      else if(a=="--input") input_path=next();
      else if(a=="--raw") raw_path=next();
      else if(a=="--ppm") ppm_dir=next();
      else if(a=="--trace") trace_path=next();
      else if(a=="--scale") scale=std::stoi(next());
      else if(a=="--view") {
        const std::string v=next();view=-1;
        for(int n=0;n<3;++n) if(v==views[n]) view=n;
        if(view<0) throw std::runtime_error("--view is whole, fit or stretch");
      }
      else throw std::runtime_error("unknown option "+a);
    }
    std::vector<uint8_t> rom=load_file(rom_path),cart;
    if(!cart_path.empty()) cart=load_file(cart_path);
    auto machine=std::make_unique<Console>(rom,cart);
    bool platform_failed=false;
    std::ofstream trace;
    if(!trace_path.empty()) trace.open(trace_path);
    machine->on_diagnostic=[&](uint8_t v) {
      if(v==0xef) platform_failed=true;
      if(trace.is_open()) trace<<machine->frame_index<<" "<<std::hex<<unsigned(v)<<std::dec<<"\n";
    };

    if(headless>=0) {
      std::map<long,uint8_t> script;
      if(!input_path.empty()) {
        std::ifstream f(input_path);std::string line;
        while(std::getline(f,line)) {
          line=line.substr(0,line.find('#'));
          std::istringstream s(line);long frame;std::string buttons;
          if(s>>frame>>buttons) script[frame]=uint8_t(std::stoul(buttons,nullptr,16));
        }
      }
      std::ofstream raw;
      if(!raw_path.empty()) raw.open(raw_path,std::ios::binary);
      std::vector<uint16_t> last;unsigned distinct=0;
      const auto start=std::chrono::steady_clock::now();
      for(long frame=0;frame<headless;++frame) {
        auto held=script.upper_bound(frame);
        machine->buttons=held==script.begin() ? 0:std::prev(held)->second;
        if(!machine->run_frame()) throw std::runtime_error("no picture: the CPU stopped");
        machine->audio.clear();
        if(raw.is_open()) raw.write(reinterpret_cast<const char *>(machine->picture.data()),std::streamsize(machine->picture.size()*2));
        if(machine->picture!=last) {
          if(!ppm_dir.empty()) { char name[64];std::snprintf(name,sizeof name,"/%06ld.ppm",frame);write_ppm(ppm_dir+name,machine->picture); }
          ++distinct;last=machine->picture;
        }
        if(platform_failed) throw std::runtime_error("the ROM reported a platform fault at frame "+std::to_string(frame));
        if(!machine->fault.empty()) throw std::runtime_error(machine->fault+" at frame "+std::to_string(frame));
      }
      const double seconds=std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count();
      std::cout<<"ran "<<headless<<" frames ("<<distinct<<" distinct) in "<<seconds<<" s; "
               <<machine->blits<<" blitter commands; diagnostic "<<std::hex<<unsigned(machine->diagnostic)
               <<"; pc "<<machine->cpu.pc<<std::dec<<"\n";
      return 0;
    }

    if(SDL_Init(SDL_INIT_VIDEO|SDL_INIT_AUDIO)!=0) throw std::runtime_error(SDL_GetError());
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY,"0");
    SDL_Window *window=SDL_CreateWindow("Circuit Courier cube | arrows move, Z is A, X is B, Enter is Start",
      SDL_WINDOWPOS_CENTERED,SDL_WINDOWPOS_CENTERED,320*scale,204*scale,SDL_WINDOW_RESIZABLE);
    if(!window) throw std::runtime_error(SDL_GetError());
    SDL_Renderer *renderer=SDL_CreateRenderer(window,-1,SDL_RENDERER_SOFTWARE);
    SDL_Texture *texture=SDL_CreateTexture(renderer,SDL_PIXELFORMAT_ARGB8888,SDL_TEXTUREACCESS_STREAMING,320,204);
    SDL_SetTextureScaleMode(texture,SDL_ScaleModeNearest);
    SDL_AudioSpec wanted{};wanted.freq=48000;wanted.format=AUDIO_S16SYS;wanted.channels=2;wanted.samples=1024;
    SDL_AudioDeviceID audio=SDL_OpenAudioDevice(nullptr,0,&wanted,nullptr,0);
    if(audio) SDL_PauseAudioDevice(audio,0);
    bool quit=false,paused=false,fullscreen=false;unsigned shots=0;
    const auto period=std::chrono::duration<double>(Console::FRAME/Console::CPU_HZ);
    auto deadline=std::chrono::steady_clock::now();
    std::vector<uint32_t> argb(320*204);
    while(!quit) {
      SDL_Event e;
      while(SDL_PollEvent(&e)) {
        if(e.type==SDL_QUIT) quit=true;
        if(e.type==SDL_KEYDOWN && !e.key.repeat) switch(e.key.keysym.scancode) {
          case SDL_SCANCODE_ESCAPE: quit=true;break;
          case SDL_SCANCODE_P: paused=!paused;break;
          case SDL_SCANCODE_R: { auto hook=machine->on_diagnostic;machine=std::make_unique<Console>(rom,cart);machine->on_diagnostic=hook; } break;
          case SDL_SCANCODE_F10: view=(view+1)%3;std::cout<<"view: "<<views[view]<<std::endl;break;
          case SDL_SCANCODE_F11: fullscreen=!fullscreen;SDL_SetWindowFullscreen(window,fullscreen?SDL_WINDOW_FULLSCREEN_DESKTOP:0);break;
          case SDL_SCANCODE_F12: { char name[64];std::snprintf(name,sizeof name,"cubeplay-%04u.ppm",shots++);write_ppm(name,machine->picture);break; }
          default: break;
        }
      }
      const Uint8 *k=SDL_GetKeyboardState(nullptr);
      uint8_t b=0;
      if(k[SDL_SCANCODE_RIGHT]||k[SDL_SCANCODE_D]) b|=1;
      if(k[SDL_SCANCODE_LEFT]||k[SDL_SCANCODE_A]) b|=2;
      if(k[SDL_SCANCODE_DOWN]||k[SDL_SCANCODE_S]) b|=4;
      if(k[SDL_SCANCODE_UP]||k[SDL_SCANCODE_W]) b|=8;
      if(k[SDL_SCANCODE_Z]||k[SDL_SCANCODE_SPACE]) b|=16;
      if(k[SDL_SCANCODE_X]) b|=32;
      if(k[SDL_SCANCODE_RETURN]) b|=64;
      if(k[SDL_SCANCODE_BACKSPACE]) b|=128;
      if(!paused) {
        machine->buttons=b;
        machine->run_frame();
        if(audio) {
          if(SDL_GetQueuedAudioSize(audio)>48000u) SDL_ClearQueuedAudio(audio);
          SDL_QueueAudio(audio,machine->audio.data(),Uint32(machine->audio.size()*2));
        }
        machine->audio.clear();
        if(!machine->fault.empty()) { std::cerr<<"hardware rule broken: "<<machine->fault<<"\n";machine->fault.clear(); }
      }
      for(size_t i=0;i<argb.size();++i) {
        const uint16_t p=machine->picture[i];
        argb[i]=0xff000000u|uint32_t((p>>8)&15)*0x110000u|uint32_t((p>>4)&15)*0x1100u|uint32_t(p&15)*0x11u;
      }
      SDL_UpdateTexture(texture,nullptr,argb.data(),320*4);
      int ww=0,wh=0;SDL_GetRendererOutputSize(renderer,&ww,&wh);
      SDL_Rect to{0,0,ww,wh};                          // stretch
      if(view==0) {                                    // whole-number scale
        const int n=std::max(1,std::min(ww/320,wh/204));
        to={(ww-320*n)/2,(wh-204*n)/2,320*n,204*n};
      } else if(view==1) {                             // largest fit, same shape
        if(ww*204>wh*320) { to.w=wh*320/204;to.x=(ww-to.w)/2; }
        else { to.h=ww*204/320;to.y=(wh-to.h)/2; }
      }
      SDL_SetRenderDrawColor(renderer,0,0,0,255);
      SDL_RenderClear(renderer);SDL_RenderCopy(renderer,texture,nullptr,&to);SDL_RenderPresent(renderer);
      deadline+=std::chrono::duration_cast<std::chrono::steady_clock::duration>(period);
      const auto now=std::chrono::steady_clock::now();
      if(deadline>now) SDL_Delay(Uint32(std::chrono::duration<double,std::milli>(deadline-now).count()));
      else deadline=now;
    }
    if(audio) SDL_CloseAudioDevice(audio);
    SDL_DestroyTexture(texture);SDL_DestroyRenderer(renderer);SDL_DestroyWindow(window);SDL_Quit();
    return 0;
  } catch(const std::exception &e) { std::cerr<<"FAIL: "<<e.what()<<"\n";return 1; }
}
