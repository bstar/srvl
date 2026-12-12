// SPDX-License-Identifier: GPL-2.0-or-later
// The prototype console's front end and self-test for the scrolling game.
#include "machine.hpp"
#include <SDL.h>
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>
#include <thread>

namespace fs=std::filesystem;
static void check(bool value,const std::string& message) {
    if (!value) throw std::runtime_error(message);
}
static void sdl_check(bool value,const std::string& message) {
    check(value,message+": "+SDL_GetError());
}

struct Input {
    std::array<bool,SDL_NUM_SCANCODES> keys{};
    uint8_t controller=0, analog=0;
    bool paused=false, quit=false, reset=false, fullscreen=false;
    uint8_t buttons() const {
        uint8_t b=controller|analog;
        if (keys[SDL_SCANCODE_RIGHT]||keys[SDL_SCANCODE_D]) b|=1;
        if (keys[SDL_SCANCODE_LEFT]||keys[SDL_SCANCODE_A]) b|=2;
        if (keys[SDL_SCANCODE_DOWN]||keys[SDL_SCANCODE_S]) b|=4;
        if (keys[SDL_SCANCODE_UP]||keys[SDL_SCANCODE_W]) b|=8;
        if (keys[SDL_SCANCODE_Z]||keys[SDL_SCANCODE_SPACE]) b|=16;
        if (keys[SDL_SCANCODE_X]) b|=32;
        if (keys[SDL_SCANCODE_RETURN]) b|=64;
        if (keys[SDL_SCANCODE_BACKSPACE]) b|=128;
        return b;
    }
    static uint8_t controller_bit(unsigned button) {
        switch(button) {
            case SDL_CONTROLLER_BUTTON_DPAD_RIGHT:return 1;
            case SDL_CONTROLLER_BUTTON_DPAD_LEFT:return 2;
            case SDL_CONTROLLER_BUTTON_DPAD_DOWN:return 4;
            case SDL_CONTROLLER_BUTTON_DPAD_UP:return 8;
            case SDL_CONTROLLER_BUTTON_A:return 16;
            case SDL_CONTROLLER_BUTTON_B:return 32;
            case SDL_CONTROLLER_BUTTON_START:return 64;
            case SDL_CONTROLLER_BUTTON_BACK:return 128;
            default:return 0;
        }
    }
    void event(const SDL_Event& e) {
        if (e.type==SDL_QUIT) quit=true;
        if (e.type==SDL_WINDOWEVENT && e.window.event==SDL_WINDOWEVENT_FOCUS_LOST) {
            keys.fill(false); controller=analog=0;
        }
        if (e.type==SDL_KEYDOWN || e.type==SDL_KEYUP) {
            const auto key=e.key.keysym.scancode;
            if (unsigned(key)<keys.size()) keys[key]=e.type==SDL_KEYDOWN;
            if (e.type==SDL_KEYDOWN && !e.key.repeat) {
                if (key==SDL_SCANCODE_ESCAPE) quit=true;
                if (key==SDL_SCANCODE_P) paused=!paused;
                if (key==SDL_SCANCODE_R) reset=true;
                if (key==SDL_SCANCODE_F11) fullscreen=!fullscreen;
            }
        }
        if (e.type==SDL_CONTROLLERBUTTONDOWN) controller|=controller_bit(e.cbutton.button);
        if (e.type==SDL_CONTROLLERBUTTONUP) controller&=uint8_t(~controller_bit(e.cbutton.button));
        if (e.type==SDL_CONTROLLERAXISMOTION) {
            if (e.caxis.axis==SDL_CONTROLLER_AXIS_LEFTX) {
                analog&=uint8_t(~3);
                if (e.caxis.value>12000) analog|=1;
                if (e.caxis.value< -12000) analog|=2;
            }
            if (e.caxis.axis==SDL_CONTROLLER_AXIS_LEFTY) {
                analog&=uint8_t(~12);
                if (e.caxis.value>12000) analog|=4;
                if (e.caxis.value< -12000) analog|=8;
            }
        }
    }
};

class Application {
public:
    Console console;
    Input input;
    SDL_Window* window=nullptr;
    SDL_Renderer* renderer=nullptr;
    SDL_Texture* texture=nullptr;
    SDL_GameController* controller=nullptr;
    SDL_AudioDeviceID audio=0;
    bool fullscreen_applied=false;
    Application(bool hidden,bool no_audio) {
        sdl_check(SDL_Init(SDL_INIT_VIDEO|SDL_INIT_AUDIO|SDL_INIT_GAMECONTROLLER)==0,"SDL initialization failed");
        SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY,"0");
        window=SDL_CreateWindow("Circuit Courier - SRVL | Arrows steer, Z jam/start, X slow",
            SDL_WINDOWPOS_CENTERED,SDL_WINDOWPOS_CENTERED,960,612,
            SDL_WINDOW_RESIZABLE|(hidden?SDL_WINDOW_HIDDEN:SDL_WINDOW_SHOWN));
        sdl_check(window,"Cannot create window");
        // Software rendering works on ordinary Wayland/X11 desktops without a
        // host OpenGL driver package being injected into the Nix environment.
        renderer=SDL_CreateRenderer(window,-1,SDL_RENDERER_SOFTWARE);
        sdl_check(renderer,"Cannot create renderer");
        sdl_check(SDL_RenderSetLogicalSize(renderer,Console::width,Console::height)==0,"Cannot set logical display size");
        sdl_check(SDL_RenderSetIntegerScale(renderer,SDL_TRUE)==0,"Cannot set integer scaling");
        texture=SDL_CreateTexture(renderer,SDL_PIXELFORMAT_ARGB8888,SDL_TEXTUREACCESS_STREAMING,
            Console::width,Console::height);
        sdl_check(texture,"Cannot create pixel texture");
        for (int i=0;i<SDL_NumJoysticks();++i) if (SDL_IsGameController(i)) {
            controller=SDL_GameControllerOpen(i);
            if (controller) break;
        }
        if (!no_audio) {
            SDL_AudioSpec wanted{};
            wanted.freq=48000; wanted.format=AUDIO_S16SYS; wanted.channels=2; wanted.samples=1024;
            audio=SDL_OpenAudioDevice(nullptr,0,&wanted,nullptr,0);
            if (audio) SDL_PauseAudioDevice(audio,0);
            else std::cerr<<"Audio device unavailable: "<<SDL_GetError()<<"\n";
        }
    }
    ~Application() {
        if (audio) SDL_CloseAudioDevice(audio);
        if (controller) SDL_GameControllerClose(controller);
        if (texture) SDL_DestroyTexture(texture);
        if (renderer) SDL_DestroyRenderer(renderer);
        if (window) SDL_DestroyWindow(window);
        SDL_Quit();
    }
    void poll() {
        SDL_Event e;
        const bool was_paused=input.paused;
        while (SDL_PollEvent(&e)) {
            input.event(e);
            if (e.type==SDL_CONTROLLERDEVICEADDED && !controller)
                controller=SDL_GameControllerOpen(e.cdevice.which);
            if (e.type==SDL_CONTROLLERDEVICEREMOVED && controller &&
                SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(controller))==e.cdevice.which) {
                SDL_GameControllerClose(controller); controller=nullptr;
                input.controller=input.analog=0;
            }
        }
        if (input.paused!=was_paused && audio) {
            SDL_ClearQueuedAudio(audio);
            SDL_PauseAudioDevice(audio,input.paused);
        }
        if (input.reset) {
            console.reset(); input.reset=false;
            if (audio) SDL_ClearQueuedAudio(audio);
        }
        if (input.fullscreen!=fullscreen_applied) {
            sdl_check(SDL_SetWindowFullscreen(window,input.fullscreen?SDL_WINDOW_FULLSCREEN_DESKTOP:0)==0,"Fullscreen failed");
            fullscreen_applied=input.fullscreen;
        }
    }
    void step(bool queue_audio=true) {
        poll();
        if (!input.paused && !input.quit) {
            console.frame(input.buttons());
            if (audio && queue_audio) {
                // Bound queue latency if the host suspends or changes audio devices.
                if (SDL_GetQueuedAudioSize(audio)>48000u*2u*2u/4u) SDL_ClearQueuedAudio(audio);
                sdl_check(SDL_QueueAudio(audio,console.audio.data(),Uint32(console.audio.size()*sizeof(int16_t)))==0,"Audio queue failed");
            }
        }
    }
    void draw(bool present=true) {
        sdl_check(SDL_UpdateTexture(texture,nullptr,console.pixels.data(),Console::width*4)==0,"Texture upload failed");
        SDL_SetRenderDrawColor(renderer,0,0,0,255);
        sdl_check(SDL_RenderClear(renderer)==0,"Render clear failed");
        sdl_check(SDL_RenderCopy(renderer,texture,nullptr,nullptr)==0,"Pixel rendering failed");
        if (present) SDL_RenderPresent(renderer);
    }
};

static void key(SDL_Scancode code,bool down) {
    SDL_Event event{};
    event.type=down?SDL_KEYDOWN:SDL_KEYUP;
    event.key.state=down?SDL_PRESSED:SDL_RELEASED;
    event.key.keysym.scancode=code;
    event.key.keysym.sym=SDL_GetKeyFromScancode(code);
    sdl_check(SDL_PushEvent(&event)==1,"Synthetic keyboard event was rejected");
}
static void write_wav(const fs::path& path,const std::vector<int16_t>& samples) {
    std::ofstream f(path,std::ios::binary);
    check(bool(f),"Cannot write WAV");
    auto u16=[&](uint16_t v) { f.put(char(v)); f.put(char(v>>8)); };
    auto u32=[&](uint32_t v) { u16(uint16_t(v)); u16(uint16_t(v>>16)); };
    f.write("RIFF",4); u32(uint32_t(36+samples.size()*2)); f.write("WAVEfmt ",8);
    u32(16);u16(1);u16(2);u32(48000);u32(48000*4);u16(4);u16(16);
    f.write("data",4);u32(uint32_t(samples.size()*2));
    for (auto sample:samples) u16(uint16_t(sample));
}

// Test-only maze model, read from the copy of the circuit the CPU keeps in RAM.
// Junction n is column n%32, row n/32; its sprite sits at 16+32*column,
// 16+32*row in world pixels.
struct Maze {
    static constexpr int columns=32, rows=12, nodes=columns*rows;
    std::array<uint8_t,nodes> masks{};
    static constexpr std::array<int,4> delta={1,-1,columns,-columns};
    static constexpr std::array<uint8_t,4> bits={1,2,4,8};
    static int x(int n) { return 16+(n%columns)*32; }
    static int y(int n) { return 16+(n/columns)*32; }
    static int node(int px,int py) { return px/32+(py/32)*columns; }
    explicit Maze(const Console& c) {
        for (int n=0;n<nodes;++n) masks[n]=c.mask(unsigned(n%columns),unsigned(n/columns));
        for (int n=0;n<nodes;++n) {
            unsigned exits=0;
            for (unsigned d=0;d<4;++d) if (masks[n]&bits[d]) {
                ++exits;
                const int next=n+delta[d];
                check(next>=0 && next<nodes && (d>1 || next/columns==n/columns) && (masks[next]&bits[d^1]),
                      "Maze edge leaves the grid or is not reciprocal");
            }
            check(exits>=2,"Maze has a dead end");
        }
        const auto from_origin=distances(0);
        for (int n=0;n<nodes;++n) check(from_origin[n]>=0,"Maze has unreachable junctions");
    }
    unsigned edges() const {
        unsigned count=0;
        for (auto mask:masks) for (auto bit:bits) if (mask&bit) ++count;
        return count/2;
    }
    std::array<int,nodes> distances(int root) const {
        std::array<int,nodes> d;d.fill(-1);d[root]=0;
        std::array<int,nodes> queue{};queue[0]=root;unsigned head=0,tail=1;
        while (head<tail) {
            const int n=queue[head++];
            for (unsigned k=0;k<4;++k) if (masks[n]&bits[k]) {
                const int next=n+delta[k];
                if (d[next]<0) { d[next]=d[n]+1;queue[tail++]=next; }
            }
        }
        return d;
    }
    int direction(int root,int goal,const std::array<bool,nodes>& blocked={}) const {
        std::array<int,nodes> first;first.fill(-1);first[root]=0;
        std::array<int,nodes> queue{};queue[0]=root;unsigned head=0,tail=1;
        while (head<tail) {
            const int n=queue[head++];
            if (n==goal) return first[n];
            for (unsigned d=0;d<4;++d) if (masks[n]&bits[d]) {
                const int next=n+delta[d];
                if (first[next]>=0 || blocked[next]) continue;
                first[next]=n==root?bits[d]:first[n];queue[tail++]=next;
            }
        }
        return -1;
    }
    unsigned distance(int root,int goal) const { return unsigned(distances(root)[goal]); }
    bool on_rail(int px,int py) const {
        px-=16;py-=16;
        if (px<0 || px>31*32 || py<0 || py>11*32 || ((px%32)!=0 && (py%32)!=0)) return false;
        const int n=px/32+(py/32)*columns;
        if (px%32) return masks[n]&1;
        if (py%32) return masks[n]&4;
        return true;
    }
    // The tile and colors the game should show for world tile tx,ty.
    std::pair<uint8_t,uint8_t> tile(int tx,int ty) const {
        if (tx<2 || tx>=128 || ty<2 || ty>=48) return {2,0x30};
        const int lx=tx-2,ly=ty-2,n=lx/4+(ly/4)*columns;
        const bool right=lx&2,lower=ly&2;
        const bool open=!right && !lower ? true : right && lower ? false : right ? (masks[n]&1) : (masks[n]&4);
        return open?std::pair<uint8_t,uint8_t>{1,0xa0}:std::pair<uint8_t,uint8_t>{9,0x32};
    }
};

struct MazeDriver {
    int last_x=-1,last_y=-1,heading=0,flee=0;
    // goal: a junction, by default the current objective.
    uint8_t input(const Console& c,const Maze& maze,int override_goal=-1,bool pulses=true) {
        const int px=int(c.player_x()),py=int(c.player_y());
        if (last_x>=0 && px!=last_x) heading=px>last_x?1:2;
        if (last_y>=0 && py!=last_y) heading=py>last_y?4:8;
        last_x=px;last_y=py;
        const unsigned objective=c.score()+1;
        const int goal=override_goal>=0?override_goal:
            int(c.layout_c(objective)+c.layout_r(objective)*Maze::columns);
        const bool ready=c.hud(3,3)=='J' && c.hud(3,7)=='R';
        std::array<bool,Maze::nodes> blocked{};
        if (!c.jammed()) for (unsigned i=0;i<c.enemies();++i) {
            const int ex=int(c.enemy_x(i)),ey=int(c.enemy_y(i));
            for (int n=0;n<Maze::nodes;++n)
                if (std::max(std::abs(Maze::x(n)-ex),std::abs(Maze::y(n)-ey))<22) blocked[n]=true;
        }
        auto threat=[&](int dir,int horizon) {
            if (c.jammed()) return false;
            const int dx=dir==1?2:dir==2?-2:0,dy=dir==4?2:dir==8?-2:0;
            for (int t=1;t<=horizon;++t) for (unsigned i=0;i<c.enemies();++i)
                if (std::max(std::abs(px+dx*t-int(c.enemy_x(i))),
                             std::abs(py+dy*t-int(c.enemy_y(i))))<10+t) return true;
            return false;
        };
        const int ox=(px-16)%32,oy=(py-16)%32;
        int root=Maze::node(px,py),remaining=0;
        if (ox) {
            root=(px-16)/32+((py-16)/32)*Maze::columns;
            if (heading==1) { ++root;remaining=32-ox; } else remaining=ox;
        } else if (oy) {
            root=(px-16)/32+((py-16)/32)*Maze::columns;
            if (heading==4) { root+=Maze::columns;remaining=32-oy; } else remaining=oy;
        }
        auto opposite=[](int dir) { return dir==1?2:dir==2?1:dir==4?8:dir==8?4:0; };
        if ((ox || oy) && !ready && threat(heading,4) && flee==0) {
            flee=12;heading=opposite(heading);return uint8_t(heading);
        }
        if (flee>0 && (ox || oy)) { --flee;return uint8_t(heading); }
        int direction=maze.direction(root,goal,blocked);
        if (direction<0) direction=maze.direction(root,goal);
        if (direction==0) direction=heading;
        if (ox || oy) {
            if (remaining>4 || direction==opposite(heading)) direction=heading;
        } else if (!ready && threat(direction,10)) {
            // At a junction choose an escape when the shortest route is occupied.
            int best=-10000;
            const auto to_goal=maze.distances(goal);
            for (unsigned d=0;d<4;++d) if (maze.masks[root]&Maze::bits[d]) {
                const int next=root+Maze::delta[d];
                int clearance=10000;
                for (unsigned i=0;i<c.enemies();++i)
                    clearance=std::min(clearance,std::abs(Maze::x(next)-int(c.enemy_x(i)))+
                                                std::abs(Maze::y(next)-int(c.enemy_y(i))));
                const int merit=clearance-to_goal[next]*3-(threat(Maze::bits[d],10)?1000:0);
                if (merit>best) { best=merit;direction=Maze::bits[d]; }
            }
        }
        const uint8_t jam=pulses && ready && threat((ox || oy)?heading:direction,10)?16:0;
        if (jam) flee=0;
        return uint8_t(direction)|jam;
    }
};

// What the machine measured about itself during the run, if it measures anything.
static void write_load(const Console& c,const fs::path& out) {
    c.report(std::cout);
#ifdef SRVL_ENHANCED
    std::ofstream file(out/"load.json");
    file<<"{\"machine\":\""<<Console::name<<"\",";
    c.report(file,true);
    file<<"}\n";
#endif
}

// What a frame of play must show, given where everything was when the frame
// began: the view is drawn before the rules run.
struct Before {
    int px=0,py=0;
    unsigned score=0;
};
static void check_view(const Console& c,const Maze& maze,const Before& b) {
    const int cam_x=int(c.cam_x()),cam_y=int(c.cam_y());
    check(cam_x==std::clamp(b.px-152,0,720) && cam_y==std::clamp(b.py-78,0,228),
          "Camera does not follow the courier within the world");
    check(c.writes[0x4028]==(cam_x&255) && c.writes[0x4029]==((cam_x>>8)&1) &&
          c.writes[0x402a]==((cam_y-32)&255) && c.writes[0x402b]==32,"Scroll registers disagree with the camera");
    // Every cell the view can show must hold the right part of the maze.
    for (int ty=cam_y/8;ty<=cam_y/8+22;++ty) for (int tx=cam_x/8;tx<=cam_x/8+40;++tx) {
        const unsigned cell=unsigned((ty&31)*64+(tx&63));
        const auto [tile,attr]=maze.tile(tx,ty);
        check(c.writes[Console::tiles_base+cell]==tile && c.writes[Console::tiles_base+0x800+cell]==attr,
              "Map cell in view does not match the maze at "+std::to_string(tx)+","+std::to_string(ty));
    }
    const auto* sprite=&c.writes[Console::sprites_base];
    check((sprite[0]|((sprite[1]&1)<<8))==((b.px-cam_x)&511) && sprite[2]==b.py-cam_y+32 && (sprite[5]&1),
          "Courier sprite is not where the camera puts it");
    // The arrow shows exactly when the objective is out of view, and points at it.
    const unsigned objective=b.score+1;
    const int ox=16+32*int(c.layout_c(objective)),oy=16+32*int(c.layout_r(objective));
    // The arrow keeps a margin from the view's edges, where a TV may crop the
    // picture, and shows unless the objective is wholly inside that margin.
    const bool visible=ox-cam_x>=16 && ox-cam_x<=288 && oy-cam_y>=4 && oy-cam_y<=144;
    const auto* arrow=sprite+24;
    if (visible) check(arrow[5]==0,"Arrow shown while the objective is in view");
    else {
        const int flags=1|(ox<b.px?2:0)|(oy<b.py?4:0);
        const int ax=arrow[0]|((arrow[1]&1)<<8);
        check(arrow[5]==flags && arrow[3]>=8 && arrow[3]<=10,"Arrow does not point at the objective");
        check(ax>=16 && ax<=288 && arrow[2]>=32+4 && arrow[2]<=32+144,"Arrow left the safe area of the view");
        if (arrow[3]==8) check(std::abs(ox-b.px)>=2*std::abs(oy-b.py) || std::abs(ox-b.px)>=255,"Horizontal arrow for a steep target");
        if (arrow[3]==9) check(std::abs(oy-b.py)>=2*std::abs(ox-b.px),"Vertical arrow for a shallow target");
    }
}

// brief stops after the boot, input, movement and timer checks: enough to show
// the game running where a whole campaign would take too long to simulate.
static void self_test(Application& app,const fs::path& out,bool brief=false) {
    fs::create_directories(out);
    auto& c=app.console;
    uint8_t held=0;
    const std::array<SDL_Scancode,8> codes={SDL_SCANCODE_RIGHT,SDL_SCANCODE_LEFT,SDL_SCANCODE_DOWN,
        SDL_SCANCODE_UP,SDL_SCANCODE_Z,SDL_SCANCODE_X,SDL_SCANCODE_RETURN,SDL_SCANCODE_BACKSPACE};
    auto controls=[&](uint8_t bits) {
        for (unsigned i=0;i<8;++i) if ((held^bits)&(1u<<i)) key(codes[i],bits&(1u<<i));
        held=bits;
    };
    std::vector<int16_t> captured_audio;
    unsigned views_checked=0,arrows_seen=0,hurried=0;uint64_t peak=0;
    // Title, then one piece per circuit, Ode to Joy on a clear and the
    // funeral march on a lost link (firmware/music-data.inc).
    auto expected_track=[&](unsigned state) { return state==0 ? 0u:state==1 ? c.level()+1:state==2 ? 5u:6u; };
    auto displayed_clock=[&](unsigned row,unsigned column) {
        auto at=[&](unsigned n) { return c.hud(row,column+n); };
        check(at(2)==':' && at(5)=='.',"Timer is not MM:SS.mmm");
        auto digit=[&](unsigned n) {
            check(at(n)>='0' && at(n)<='9',"Invalid timer digit");
            return unsigned(at(n)-'0');
        };
        return (digit(0)*10+digit(1))*60000+(digit(3)*10+digit(4))*1000+
               digit(6)*100+digit(7)*10+digit(8);
    };
    auto frames=[&](unsigned n,uint8_t bits=0) {
        controls(bits);
        for (unsigned i=0;i<n;++i) {
            const auto previous_state=c.state();
            Before before{int(c.player_x()),int(c.player_y()),c.score()};
            std::array<int,10> previous_enemy_x{},previous_enemy_y{};
            for (unsigned j=0;j<c.enemies() && j<10;++j) {
                previous_enemy_x[j]=int(c.enemy_x(j));previous_enemy_y[j]=int(c.enemy_y(j));
            }
            const auto sleeps_before=c.sleeps;const auto fetches_before=c.opcode_fetches;
            app.step(false);
            if (previous_state==1 && c.state()==1) {
                // Every frame of play must finish its update and sleep: an
                // overrun would show half-moved actors and drop a step.
                peak=std::max(peak,c.opcode_fetches-fetches_before);
                check(c.sleeps!=sleeps_before,"Game update overran a video frame on circuit "+std::to_string(c.level()+1)+
                      " ("+std::to_string(c.opcode_fetches-fetches_before)+" instructions)");
            }
            if (previous_state==1 && c.state()==1) {
                const Maze maze(c);
                check(maze.on_rail(int(c.player_x()),int(c.player_y())),"Courier left a rail or entered a wall");
                check(std::abs(int(c.player_x())-before.px)+std::abs(int(c.player_y())-before.py)<=2,
                      "Courier moved diagonally or exceeded rail speed");
                check(c.enemies()<=10,"Too many guards");
                for (unsigned j=0;j<c.enemies();++j) {
                    const int moved=std::abs(int(c.enemy_x(j))-previous_enemy_x[j])+
                                    std::abs(int(c.enemy_y(j))-previous_enemy_y[j]);
                    check(moved<=1,"Guard exceeded one pixel per frame");
                    check(maze.on_rail(int(c.enemy_x(j)),int(c.enemy_y(j))),"Guard crossed a wall");
                    check(!c.jammed() || moved==0,"Jammed guard did not freeze");
                }
                check_view(c,maze,before);
                ++views_checked;
                if (c.writes[Console::sprites_base+29]) ++arrows_seen;
            }
            check(c.diagnostic()!=0xee,"CPU-executed RAM/ROM/unmapped bus test failed");
            // The player picks its piece from the state at the start of the
            // frame, so a frame that changes state may still play the old one.
            check(c.music_track()==expected_track(c.state()) || c.music_track()==expected_track(previous_state),
                  "Music track "+std::to_string(c.music_track())+" does not match game state "+std::to_string(c.state()));
            if (previous_state==1 && c.state()==1) {
                // The HUD clock is at most two frames behind the timer.
                const int remaining=int(c.deadline())-int(displayed_clock(2,8));
                if (remaining>15100) check(!c.hurry(),"Music hurried with more than 15 s left");
                if (remaining<14900) check(c.hurry(),"Music did not hurry in the last 15 s");
                hurried+=c.hurry();
            } else check(!c.hurry(),"Music hurried outside play");
            c.check_frame();
            captured_audio.insert(captured_audio.end(),c.audio.begin(),c.audio.end());
        }
    };
    auto ready=[&] {
        for (unsigned i=0;i<60 && !(c.diagnostic()&0x80);++i) frames(1);
        check(c.diagnostic()==0x80,"ROM did not boot to title/zero score");
        frames(2);
    };
    auto clock_ms=[&](unsigned column) { return displayed_clock(2,column); };
    auto start=[&](unsigned expected_level=0) {
        // Building a circuit takes the CPU a few frames (layout, route search).
        frames(1,16);
        for (unsigned i=0;i<30 && c.state()!=1;++i) frames(1);
        check(c.state()==1 && c.score()==0 && c.level()==expected_level,"A did not start the expected circuit");
        check(c.hud(0,37)=='1'+int(expected_level),"Status bar shows the wrong circuit");
        const unsigned guards=4+2*expected_level;
        check(c.enemies()==guards && c.hud(0,29)=='0'+int(guards%10) &&
              c.hud(0,28)==(guards>=10?'1':0),"Status bar shows the wrong guard count");
    };
    auto reset=[&] {
        controls(0);key(SDL_SCANCODE_R,true);app.poll();key(SDL_SCANCODE_R,false);
        ready();
    };
    ready();
    check(c.opcode_fetches>1000 && c.bus_writes>4000,"Boot did not exercise the HDL CPU and bus");
    // The title plays its piece on all three music voices, not the effects voice.
    auto music_notes=[&] { return std::array<unsigned,4>(c.note_ons); };
    {
        const auto before=music_notes();
        frames(240);
        for (unsigned v=0;v<3;++v)
            check(c.note_ons[v]-before[v]>=4,"Title music voice "+std::to_string(v)+" played too few notes");
        check(c.note_ons[3]==before[3],"The title played a sound effect");
        check(c.music_track()==0,"The title is not playing its piece");
    }
    const auto non_background=std::count_if(c.pixels.begin(),c.pixels.end(),[](uint32_t p) { return (p&0xffffff)!=0x001122; });
    check(non_background>2000,"Boot framebuffer lacks the ROM-drawn display");
    c.screenshot((out/"title.ppm").string());
    // Read back the actual SDL-rendered client surface, verifying nearest-neighbor
    // display scaling rather than just trusting the source framebuffer.
    app.draw(false);
    int width=0,height=0;
    sdl_check(SDL_GetRendererOutputSize(app.renderer,&width,&height)==0,"Renderer size unavailable");
    check(width==960 && height==612,"Unexpected self-test render target size");
    std::vector<uint32_t> surface(unsigned(width*height));
    sdl_check(SDL_RenderReadPixels(app.renderer,nullptr,SDL_PIXELFORMAT_ARGB8888,surface.data(),width*4)==0,"Renderer readback failed");
    for (unsigned y=0;y<Console::height;++y) for (unsigned x=0;x<Console::width;++x)
        for (unsigned dy=0;dy<3;++dy) for (unsigned dx=0;dx<3;++dx)
            check((surface[(y*3+dy)*unsigned(width)+x*3+dx]&0xffffff)==(c.pixels[y*Console::width+x]&0xffffff),
                  "SDL output is not an exact 3x pixel replication");
    app.draw();
    key(SDL_SCANCODE_P,true);key(SDL_SCANCODE_P,false);app.poll();
    const auto paused_clock=c.clocks;app.step(false);
    check(c.clocks==paused_clock && app.input.paused,"Pause advanced the simulated hardware");
    key(SDL_SCANCODE_P,true);key(SDL_SCANCODE_P,false);app.poll();
    check(!app.input.paused,"Pause did not release");
    // Exercise the controller event route without requiring physical gamepads.
    SDL_Event pad{};pad.type=SDL_CONTROLLERBUTTONDOWN;pad.cbutton.button=SDL_CONTROLLER_BUTTON_A;
    sdl_check(SDL_PushEvent(&pad)==1,"Controller event injection failed");
    app.step(false);
    pad.type=SDL_CONTROLLERBUTTONUP;
    sdl_check(SDL_PushEvent(&pad)==1,"Controller release injection failed");
    for (unsigned i=0;i<30 && c.state()!=1;++i) frames(1);
    check(c.state()==1,"Controller A did not reach the ROM");
    reset();start();
    controls(1);app.poll();
    SDL_Event focus{};focus.type=SDL_WINDOWEVENT;focus.window.event=SDL_WINDOWEVENT_FOCUS_LOST;
    sdl_check(SDL_PushEvent(&focus)==1,"Focus event injection failed");app.poll();held=0;
    check(app.input.buttons()==0,"Focus loss left a movement input stuck");
    auto first_exit=[](uint8_t mask) { for (auto b:Maze::bits) if (mask&b) return b;return uint8_t(0); };
    Maze movement_maze(c);
    const int initial_node=Maze::node(int(c.player_x()),int(c.player_y()));
    const auto initial_dir=first_exit(movement_maze.masks[initial_node]);
    int px=int(c.player_x()),py=int(c.player_y());
    frames(4,initial_dir);
    check(std::abs(int(c.player_x())-px)+std::abs(int(c.player_y())-py)==8,
          "Held direction did not move along the rail");
    px=int(c.player_x());py=int(c.player_y());frames(4);
    check(int(c.player_x())==px && int(c.player_y())==py,
          "Courier kept moving after the direction was released");
    frames(2,3);
    check(int(c.player_x())==px && int(c.player_y())==py,
          "Opposing directions did not stop movement");
    frames(1,initial_dir);
    check(std::abs(int(c.player_x())-px)+std::abs(int(c.player_y())-py)==2,
          "Resuming after a mid-corridor stop snapped or failed to move");
    const auto perpendicular=uint8_t(initial_dir<=2?4:1);
    px=int(c.player_x());py=int(c.player_y());
    frames(3,perpendicular);
    check((initial_dir<=2?int(c.player_y())==py:int(c.player_x())==px),"Turn happened between junctions");
    const auto reverse=uint8_t(initial_dir==1?2:initial_dir==2?1:initial_dir==4?8:4);
    px=int(c.player_x());py=int(c.player_y());frames(1,reverse);
    check((initial_dir==1?int(c.player_x())==px-2:initial_dir==2?int(c.player_x())==px+2:
           initial_dir==4?int(c.player_y())==py-2:int(c.player_y())==py+2),"Mid-corridor reversal failed");
    reset();start();
    Maze slow_maze(c);auto n=Maze::node(int(c.player_x()),int(c.player_y()));
    px=int(c.player_x());py=int(c.player_y());
    frames(6,first_exit(slow_maze.masks[n])|32);frames(1,32);
    check(std::abs(int(c.player_x())-px)+std::abs(int(c.player_y())-py)==6,
          "Slow movement continued without a held direction");
    bool wall_checked=false;
    for (unsigned trial=0;trial<8 && !wall_checked;++trial) {
        reset();frames(trial*3);start();Maze maze(c);
        n=Maze::node(int(c.player_x()),int(c.player_y()));
        const auto blocked=first_exit(uint8_t((~maze.masks[n])&15));
        if (!blocked) continue;
        px=int(c.player_x());py=int(c.player_y());frames(6,blocked);
        check(int(c.player_x())==px && int(c.player_y())==py,"Wall did not stop rail movement");
        wall_checked=true;
    }
    check(wall_checked,"Could not exercise a blocked junction");
    auto measured=clock_ms(8);frames(60);
    check(std::abs(int(clock_ms(8)-measured)-1000)<=1,"HUD timer drift over 60 frames");
    key(SDL_SCANCODE_P,true);key(SDL_SCANCODE_P,false);app.poll();
    measured=clock_ms(8);app.step(false);
    check(clock_ms(8)==measured,"Pause changed the race timer");
    key(SDL_SCANCODE_P,true);key(SDL_SCANCODE_P,false);app.poll();
    if (brief) {
        c.screenshot((out/"gameplay.ppm").string());
        write_wav(out/"gameplay.wav",captured_audio);
        write_load(c,out);
        std::cout<<"PASS: brief run on the "<<Console::name<<" machine: boot and bus checks, SDL pixels/input/focus/pause/reset, movement, slow mode, walls, reversal and the race timer\n";
        return;
    }
    reset();start();
    frames(1,16);frames(1);
    check(c.jammed(),"Z did not jam the guards");
    frames(2);c.screenshot((out/"jammed.ppm").string());
    frames(20);
    check(c.jammed(),"Jam wore off before its advertised duration");
    // Drive straight at the nearest guard, without jamming, until contact.
    {
        MazeDriver chaser;
        for (unsigned i=0;i<4000 && c.state()==1;++i) {
            const Maze maze(c);
            const int me=Maze::node(int(c.player_x()),int(c.player_y()));
            const auto from_me=maze.distances(me);
            int prey=-1;
            for (unsigned g=0;g<c.enemies();++g) {
                const int at=Maze::node(int(c.enemy_x(g)),int(c.enemy_y(g)));
                if (prey<0 || from_me[at]<from_me[prey]) prey=at;
            }
            frames(1,uint8_t(chaser.input(c,maze,prey,false)&15));
        }
    }
    check(c.state()==3 && c.hud(3,3)=='L',"Driving into a guard did not lose the link");
    frames(2);c.screenshot((out/"link-lost.ppm").string());
    const auto failed_total=clock_ms(25),failed_level=clock_ms(8);
    frames(30);
    check(clock_ms(25)==failed_total && clock_ms(8)==failed_level,"Results menu advanced time");
    start();
    check(clock_ms(8)<100 && clock_ms(25)>=failed_total,"Retry lost the time penalty");
    reset();start();captured_audio.clear();
    std::vector<std::array<unsigned,6>> layouts;
    std::array<unsigned,4> edges{};
    unsigned failures=0,jams=0;
    unsigned prior_total=0; // frozen on the result screen before each attempt
    for (unsigned stage=0;stage<4;++stage) {
        bool cleared=false;
        const auto stage_notes=music_notes();
        for (unsigned attempt=0;attempt<6 && !cleared;++attempt) {
            Maze maze(c);MazeDriver driver;
            edges[stage]=maze.edges();
            std::array<unsigned,6> layout={c.layout_c(0),c.layout_r(0),c.layout_c(1),c.layout_r(1),c.layout_c(6),c.layout_r(6)};
            check(std::find(layouts.begin(),layouts.end(),layout)==layouts.end(),"Attempt repeated its random route");
            layouts.push_back(layout);
            std::array<int,7> points{};
            for (unsigned i=0;i<7;++i) {
                check(c.layout_c(i)<32 && c.layout_r(i)<12,"Stop outside the maze");
                points[i]=int(c.layout_c(i)+c.layout_r(i)*32);
                for (unsigned j=0;j<i;++j)
                    check(std::abs(int(c.layout_c(i))-int(c.layout_c(j)))+std::abs(int(c.layout_r(i))-int(c.layout_r(j)))>=6,
                          "Stops are closer than six junctions");
            }
            check(int(c.player_x())==Maze::x(points[0]) && int(c.player_y())==Maze::y(points[0]),"Courier did not start at the spawn");
            const auto from_spawn=maze.distances(points[0]);
            for (unsigned g=0;g<c.enemies();++g)
                check(from_spawn[Maze::node(int(c.enemy_x(g)),int(c.enemy_y(g)))]>=8,"Guard spawned too close to the courier");
            unsigned route=0;
            for (unsigned i=1;i<7;++i) route+=maze.distance(points[i-1],points[i]);
            const auto limit=displayed_clock(1,26);
            check(limit==c.deadline() && limit==route*32*(18-stage)+2000,"Deadline ignored the shortest route through every stop");
            bool captured=false;
            for (unsigned i=0;i<20000 && c.state()==1;++i) {
                const auto input=driver.input(c,maze);
                if (input&16) ++jams;
                frames(1,input);
                if (!captured && c.score()==1) {
                    c.screenshot((out/(stage==0?"gameplay.ppm":"level-"+std::to_string(stage+1)+".ppm")).string());
                    captured=true;
                }
            }
            if (c.state()!=2) {
                ++failures;prior_total=clock_ms(25);
                std::cout<<"Maze attempt lost: circuit "<<stage+1<<", packets "<<c.score()<<", "<<clock_ms(8)<<" / "<<limit<<" ms\n"<<std::flush;
                if (attempt<5) { frames(2);start(stage); }
                continue;
            }
            check(c.score()==5 && clock_ms(8)<limit,"Maze delivery did not qualify");
            check(std::abs(int(clock_ms(25)-prior_total)-int(clock_ms(8)))<=3,"Campaign time did not accumulate");
            prior_total=clock_ms(25);
            frames(2);
            if (stage==0) c.screenshot((out/"delivered.ppm").string());
            std::cout<<"Qualified circuit "<<stage+1<<": "<<clock_ms(8)<<" / "<<limit<<" ms, route "<<route
                     <<" junctions, "<<c.enemies()<<" guards\n"<<std::flush;
            const auto frozen=clock_ms(25);frames(20);
            check(clock_ms(25)==frozen,"Between-level menu advanced score");
            for (unsigned v=0;v<3;++v)
                check(c.note_ons[v]-stage_notes[v]>=20,"Circuit "+std::to_string(stage+1)+" music voice "+std::to_string(v)+" played too few notes");
            check(c.note_ons[3]-stage_notes[3]>=6,"Circuit "+std::to_string(stage+1)+" played too few sound effects");
            cleared=true;
        }
        check(cleared,"Could not qualify circuit "+std::to_string(stage+1)+" within six real attempts");
        if (stage<3) start(stage+1);
    }
    check(edges[0]>edges[1] && edges[1]>edges[2] && edges[2]>edges[3],"Later circuits are not tighter mazes");
    check(jams>0,"Maze controller did not exercise the jam mechanic");
    check(arrows_seen>100,"The arrow never pointed at an objective out of view");
    frames(2);c.screenshot((out/"campaign-complete.ppm").string());
    std::cout<<"Campaign completed with "<<failures<<" failed attempts, "<<jams<<" jam pulses, "
             <<views_checked<<" frames of view checked, "<<arrows_seen<<" with the arrow, "<<hurried<<" with hurried music; busiest frame "<<peak<<" instructions\n"<<std::flush;
    start();
    check(clock_ms(8)<100 && clock_ms(25)<100,"Campaign replay did not reset clocks");
    std::array<unsigned,2> audible{};
    for (unsigned i=0;i<captured_audio.size();++i) if (captured_audio[i]) ++audible[i&1];
    check(audible[0]>1000 && audible[1]>1000,"ROM gameplay produced insufficient audio in a stereo channel");
    write_wav(out/"gameplay.wav",captured_audio);
    check(app.audio!=0,"Self-test requires an SDL audio device (dummy driver is supported)");
    SDL_PauseAudioDevice(app.audio,1);SDL_ClearQueuedAudio(app.audio);
    app.step(true);
    check(SDL_GetQueuedAudioSize(app.audio)==c.audio.size()*sizeof(int16_t) && !c.audio.empty(),"SDL did not queue one frame of stereo samples");
    SDL_ClearQueuedAudio(app.audio);SDL_PauseAudioDevice(app.audio,0);
    reset();
    check(c.state()==0 && c.score()==0,"Hardware reset did not reboot the original ROM");
    write_load(c,out);
    std::cout<<"PASS: CPU boot/bus checks, SDL pixels/input/focus/pause/reset, movement/slow mode, guard contact/speed limit, braided 32x12 mazes, rails/walls/buffered turns/reversals, scrolling camera/streamed map/status bar/sprite placement, objective arrow, jam freeze, four-to-ten guards, randomized qualified five-packet routes, frozen menus/retry penalty, cumulative score/progression/replay, music that follows the game and a four-voice mix\n";
}

int main(int argc,char** argv) {
    try {
        bool test=false,no_audio=false,brief=false;
        unsigned max_frames=0,benchmark=0;
        fs::path output="build/game-check";
        std::string screenshot;
        for (int i=1;i<argc;++i) {
            const std::string arg=argv[i];
            auto next=[&]() -> std::string { check(i+1<argc,"Missing argument after "+arg);return argv[++i]; };
            if (arg=="--self-test") test=true;
            else if (arg=="--brief") brief=true;
            else if (arg=="--no-audio") no_audio=true;
            else if (arg=="--frames") max_frames=std::stoul(next());
            else if (arg=="--benchmark") benchmark=std::stoul(next());
            else if (arg=="--output-dir") output=next();
            else if (arg=="--screenshot") screenshot=next();
            else if (arg=="--help") {
                std::cout<<"SRVL - Circuit Courier\n"
                    <<"Arrows/WASD steer, Z/Space starts or jams guards, X slows, Enter starts.\n"
                    <<"P pauses, R resets, F11 toggles fullscreen, Esc quits. Gamepads are supported.\n"
                    <<"Options: --self-test [--brief] --output-dir DIR --benchmark FRAMES --frames N --screenshot FILE.ppm --no-audio\n";
                return 0;
            } else throw std::runtime_error("Unknown option: "+arg);
        }
        if (benchmark) {
            Console c;
            for (int i=0;i<4;++i) c.frame();
            c.frame(16);c.frame();
            const auto start=std::chrono::steady_clock::now();
            for (unsigned i=0;i<benchmark;++i) c.frame();
            const auto seconds=std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count();
            std::cout<<benchmark<<" game frames in "<<seconds<<" seconds: "<<benchmark/seconds<<" simulated fps; target 60 Hz\n";
            return 0;
        }
        Application app(test,no_audio);
        if (test) { self_test(app,output,brief);return 0; }
        std::cout<<"Circuit Courier - arrows/WASD steer, Z/Space jam/start, X slow, P pause, R reset, Esc quit.\n"
            <<"Video driver: "<<SDL_GetCurrentVideoDriver()<<"; audio: "<<(app.audio?SDL_GetCurrentAudioDriver():"disabled")<<"\n"<<std::flush;
        auto deadline=std::chrono::steady_clock::now();
        unsigned frames=0;
        while (!app.input.quit && (!max_frames || frames<max_frames)) {
            app.step();app.draw();
            if (!app.input.paused) ++frames;
            deadline+=std::chrono::nanoseconds(16666667);
            auto now=std::chrono::steady_clock::now();
            if (now<deadline) std::this_thread::sleep_until(deadline);
            else if (now-deadline>std::chrono::milliseconds(250)) deadline=now;
        }
        if (!screenshot.empty()) app.console.screenshot(screenshot);
        app.console.report(std::cout);
        return 0;
    } catch (const std::exception& e) {
        std::cerr<<"FAIL: "<<e.what()<<"\n";
        return 1;
    }
}
