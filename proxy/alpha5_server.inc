/* MSK v0.5 dedicated host. The simulation owns all game actions. The local
   controller sees only slot, team, deployment state and a short-lived ticket.
   Never publish game pointers, player identifiers, user names or addresses. */
typedef struct {
  volatile LONG sequence;
  DWORD tick,flags,signature;
  volatile LONG64 request;
  struct { DWORD ticket,state; } slots[255];
  volatile LONG64 shortcut;
  DWORD player_elites;
  DWORD server_pid;
  volatile LONG64 unix_ms;
} T5Panel;
_Static_assert(offsetof(T5Panel,slots)==24 && sizeof(T5Panel)<=4096,"server panel layout");
/* Keep a handle for the lifetime of the host. Backed by adjacent bf1bot_panel.shm
   so native Linux tools can mmap() it directly alongside Wine clients. */
static HANDLE t5_panel_file;
static T5Panel *t5_panel;

static LONG64 t5_unix_ms(void) {
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER ui = {.LowPart = ft.dwLowDateTime, .HighPart = ft.dwHighDateTime};
  return ui.QuadPart > 116444736000000000ULL
    ? (LONG64)((ui.QuadPart - 116444736000000000ULL) / 10000ULL)
    : 0;
}

static bool t5_panel_path(WCHAR *out, size_t cap) {
  if (!g_selfpath[0]) return false;
  WCHAR *bs = wcsrchr(g_selfpath, L'\\');
  WCHAR *fs = wcsrchr(g_selfpath, L'/');
  WCHAR *slash = (bs && fs) ? (bs > fs ? bs : fs) : (bs ? bs : fs);
  if (!slash) return false;
  size_t len = (size_t)(slash - g_selfpath) + 1;
  if (len + 20 > cap) return false;
  memcpy(out, g_selfpath, len * sizeof(WCHAR));
  wcscpy(out + len, L"bf1bot_panel.shm");
  return true;
}
static struct {
  Addr id,player,vehicle,body;
  DWORD ticket;
  unsigned seat,team;
  ULONGLONG due;
  bool controls;
} t5_remote[255];
static DWORD t5_ticket;

static void t5_open_panel(void) {
  WCHAR name[96], path[PATH_CAP];
  swprintf(name,ARRAYSIZE(name),L"Local\\BF1BOT-v05-server-%lu",GetCurrentProcessId());
  HANDLE backing = INVALID_HANDLE_VALUE;
  if (t5_panel_path(path, ARRAYSIZE(path))) {
    backing = CreateFileW(path, GENERIC_READ | GENERIC_WRITE,
                          FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                          NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (backing != INVALID_HANDLE_VALUE) {
      LARGE_INTEGER sz = {.QuadPart = 4096};
      SetFilePointerEx(backing, sz, NULL, FILE_BEGIN);
      SetEndOfFile(backing);
    }
  }
  HANDLE file=CreateFileMappingW(backing,NULL,PAGE_READWRITE,0,4096,name);
  if (backing != INVALID_HANDLE_VALUE) CloseHandle(backing);
  if (!file) { plog("server panel mapping failed error=%lu",GetLastError()); return; }
  if (GetLastError()!=ERROR_ALREADY_EXISTS)
    t5_panel=MapViewOfFile(file,FILE_MAP_WRITE,0,0,4096);
  if (!t5_panel) { CloseHandle(file); plog("server panel mapping unavailable"); return; }
  memset(t5_panel, 0, 4096);
  t5_panel_file=file;
  t5_ticket=GetTickCount();
  t5_panel->player_elites=a5_player_enabled;
  t5_panel->server_pid=GetCurrentProcessId();
  t5_panel->tick=(DWORD)GetTickCount64();
  t5_panel->unix_ms=t5_unix_ms();
  t5_panel->signature=0x354b534d;
  plog("server panel ready shm=bf1bot_panel.shm pid=%lu", GetCurrentProcessId());
}

static void t5_server_reset(void) {
  t5_publish_guests(NULL);
  memset(t5_remote,0,sizeof t5_remote);
  t5_swap=(SeatRequest){0};
  t5_pending_team.player=0;
  if (t5_panel) {
    InterlockedIncrement(&t5_panel->sequence);
    t5_panel->tick=(DWORD)GetTickCount64();
    t5_panel->unix_ms=t5_unix_ms();
    memset(t5_panel->slots,0,sizeof t5_panel->slots);
    InterlockedExchange64(&t5_panel->request,0);
    InterlockedExchange64(&t5_panel->shortcut,0);
    InterlockedIncrement(&t5_panel->sequence);
  }
}

static void t5_server_roster(const T5Guests *next,ULONGLONG now) {
  bool changed=!t5_active() || t5_guests.count!=next->count;
  t5_publish_guests(next);
  if (changed) plog("test5 server roster humans=%u",next->count);
  bool present[255]={0};
  for (unsigned i=0;i<next->count;i++) {
    const T5Guest *g=next->players+i;
    unsigned slot=g->slot;
    present[slot]=true;
    __typeof__(t5_remote[0]) *r=t5_remote+slot;
    if (r->id!=g->id || r->player!=g->player) {
      if (r->player && r->player==t5_swap.player) t5_swap=(SeatRequest){0};
      *r=(__typeof__(*r)){.id=g->id,.player=g->player};
    }
    unsigned seat=g->vehicle ? spot_int(g->player+0x1d30) : UINT32_MAX;
    if (!r->ticket || r->body!=g->body || r->vehicle!=g->vehicle || r->seat!=seat || r->team!=g->team) {
      r->team=g->team;
      r->ticket=t5_ticket++%0xfffff+1;
      r->body=g->body;
    }
    if (!seat || !g->vehicle || r->vehicle!=g->vehicle) r->due=0;
    else if (!r->seat && (t5_priority&T5_SEATS) && t5_drive) r->due=now+t5_driver_delay;
    r->vehicle=g->vehicle;
    r->seat=seat;
  }
  for (unsigned i=0;i<255;i++) if (!present[i] && t5_remote[i].player) {
    if (t5_remote[i].player==t5_swap.player) t5_swap=(SeatRequest){0};
    t5_remote[i]=(__typeof__(t5_remote[0])){0};
  }
  if (!t5_panel) return;
  InterlockedIncrement(&t5_panel->sequence);
  t5_panel->tick=(DWORD)now;
  t5_panel->unix_ms=t5_unix_ms();
  t5_panel->flags=(t5_priority&(T5_SEATS|T5_TEAMS))|(t5_fixed_yield ? 4u : 0u)|
                  (a5_dismount && (t5_priority&T5_SEATS) ? 8u : 0u)|16u; /* live team requests */
  memset(t5_panel->slots,0,sizeof t5_panel->slots);
  for (unsigned i=0;i<next->count;i++) {
    const T5Guest *g=next->players+i;
    t5_panel->slots[g->slot].ticket=t5_remote[g->slot].ticket;
    t5_panel->slots[g->slot].state=g->team|(g->body ? 4u : 0u)|
      (g->vehicle && g->vehicle!=g->body ? 8u : 0u)|
      (g->vehicle && g->vehicle!=g->body && a5_giant(g->vehicle,g->team) ? 16u : 0u)|
      (next->count==1 || t5_remote[g->slot].controls ? 32u : 0u);
  }
  InterlockedIncrement(&t5_panel->sequence);
}

/* Consume one operation against a freshly verified player. The request
   expires even when the simulation stalls. Never read a desktop keyboard. */
static void t5_server_input(Addr slots,unsigned count,ULONGLONG now) {
  if (!t5_active() || slots!=t5_guests.slots || count>255) return;
  uint64_t msg=t5_panel ? (uint64_t)InterlockedExchange64(&t5_panel->request,0) : 0;
  uint64_t keys=!msg && t5_panel ? (uint64_t)InterlockedExchange64(&t5_panel->shortcut,0) : 0;
  bool shortcut=!msg && keys;
  if (shortcut) msg=keys;
  unsigned slot=(msg>>4)&255,action=msg&15,ticket=(DWORD)msg>>12;
  if ((DWORD)now-(DWORD)(msg>>32)>2500) action=0;
  for (unsigned i=0;i<t5_guests.count;i++) {
    const T5Guest *g=t5_guests.players+i;
    __typeof__(t5_remote[0]) *r=t5_remote+g->slot;
    unsigned op=slot==g->slot && ticket==r->ticket ? action : 0;
    if (shortcut && ((t5_guests.count!=1 && !r->controls) || op>12)) op=0;
    bool pending=t5_swap.player==g->player,drive=r->due && now>=r->due;
    if (!(op || pending || drive)) continue;
    T5BotView live;
    if (g->slot>=count || !t5_guest_live(g,slots) || !t5_player_view(g->player,&live) ||
        !playing_team(live.team) || live.team!=g->team || live.body!=g->body || live.vehicle!=g->vehicle) {
      if (pending) t5_swap=(SeatRequest){0};
      r->due=0;
      continue;
    }
    Addr vehicle=live.vehicle==live.body ? 0 : live.vehicle;
    if (vehicle && live.seat!=r->seat) op=0;
    if (op==13 && !shortcut && ((t5_priority&(T5_SEATS|T5_TEAMS)) || t5_fixed_yield)) {
      for (unsigned j=0;j<255;j++) t5_remote[j].controls=(j==slot);
    }
    if (op==11 || op==12) {
      a5_vehicle_request(&live,op);
      continue;
    }
    if (op==1 && (t5_priority&T5_TEAMS)) {
      r->due=0;
      t5_team(t5_host+0x3a06cf0,g->player,3-live.team,1,1);
      continue;
    }
    if (op==2 && t5_fixed_yield && live.body && !vehicle)
      t5_yield_fixed(g->player,live.body,live.team);
    if ((t5_priority&T5_SEATS) && (pending || (op>=3 && op<=10 && !t5_swap.vehicle)))
      t5_seat(g->player,vehicle,pending ? 0 : 1u<<(op-3),now);
    if (drive && !t5_swap.vehicle) {
      r->due=0;
      if (vehicle && vehicle!=live.body) t5_takeover(g->player,vehicle);
    }
  }
}

/* Only the launcher's explicit "join my local server" path supplies a PID.
   A guest joining a friend's server never opens a control channel. */
static bool a5_shortcut(T5Panel *panel,unsigned key,DWORD now) {
  LONG sequence=InterlockedCompareExchange(&panel->sequence,0,0);
  if (sequence&1 || panel->signature!=0x354b534d || !panel->tick || now-panel->tick>2500 || key>10) return false;
  DWORD flags=panel->flags;
  for (unsigned i=0;i<255;i++) {
    unsigned state=panel->slots[i].state,ticket=panel->slots[i].ticket;
    if (!ticket || !(state&32) || !playing_team(state&3)) continue;
    bool mounted=(state&8)!=0;
    unsigned op;
    if (key==9) {
      if (!(flags&T5_TEAMS) || !(flags&16)) return false;
      op=1; /* F10 */
    } else if (key==10) {
      if (!(flags&4) || !((state&4) && !mounted)) return false;
      op=2; /* held E */
    } else {
      if (!(flags&T5_SEATS) || (key==8 ? (!(flags&8) || !(state&4) || (mounted && !(state&16))) : !mounted)) return false;
      op=key<8 ? key+3 : mounted ? 12 : 11;
    }
    if (sequence!=InterlockedCompareExchange(&panel->sequence,0,0)) return false;
    uint64_t msg=((uint64_t)now<<32)|(ticket<<12)|(i<<4)|op;
    return !InterlockedCompareExchange64(&panel->shortcut,(LONG64)msg,0);
  }
  return false;
}

static DWORD WINAPI a5_local_keys(void *arg) {
  T5Panel *panel=arg;
  plog("alpha5 local controls active F1-F10 E");
  unsigned held=0;
  bool active=false,yielded=false;
  DWORD use_started=0;
  while (panel->signature==0x354b534d) {
    bool focused=seat_input_focused() && !(key_state(VK_MENU)&0x8000) &&
      !(key_state(VK_CONTROL)&0x8000) && !(key_state(VK_SHIFT)&0x8000);
    unsigned down=0;
    if (focused)
      for (unsigned i=0;i<=9;i++) if (key_state(VK_F1+i)&0x8000) down|=1u<<i;
    unsigned pressed=down&~held;
    DWORD now=GetTickCount();
    if (pressed && active) {
      unsigned key=(unsigned)__builtin_ctz(pressed);
      bool sent=a5_shortcut(panel,key,now);
      if (key==9) plog("alpha5 local team submitted=%u",sent);
    }
    if (!focused || !(key_state('E')&0x8000)) {
      use_started=0; yielded=false;
    } else if (!use_started) use_started=now;
    else if (!yielded && now-use_started>=180) {
      yielded=true;
      a5_shortcut(panel,10,now);
    }
    held=down;
    active=focused;
    Sleep(focused ? 20 : 100);
  }
  UnmapViewOfFile(panel);
  return 0;
}

/* Use the running server's startup decision, even if the user has already
   edited config.txt for the next launch. Older hosts leave the tail zero. */
static bool a5_local_controls(void) {
  if (alpha_phase==ALPHA_SERVER) return false;
  HANDLE file = NULL;
  WCHAR text[16];
  DWORD n=GetEnvironmentVariableW(L"BF1BOT_ALPHA_LOCAL_PID",text,ARRAYSIZE(text));
  if (n && n<ARRAYSIZE(text) && wcsspn(text,L"0123456789")==n) {
    DWORD pid=wcstoul(text,NULL,10);
    if (pid) {
      WCHAR name[96];
      swprintf(name,ARRAYSIZE(name),L"Local\\BF1BOT-v05-server-%lu",pid);
      file=OpenFileMappingW(FILE_MAP_WRITE,FALSE,name);
    }
  }
  if (!file) {
    WCHAR path[PATH_CAP];
    if (t5_panel_path(path, ARRAYSIZE(path))) {
      HANDLE disk = CreateFileW(path, GENERIC_READ | GENERIC_WRITE,
                                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
      if (disk != INVALID_HANDLE_VALUE) {
        file = CreateFileMappingW(disk, NULL, PAGE_READWRITE, 0, 4096, NULL);
        CloseHandle(disk);
      }
    }
  }
  if (!file) return false;
  T5Panel *panel=MapViewOfFile(file,FILE_MAP_WRITE,0,0,4096);
  CloseHandle(file);
  if (!panel) { plog("alpha5 local panel unavailable"); return false; }
  LONG64 age = t5_unix_ms() - panel->unix_ms;
  if (panel->signature!=0x354b534d || (panel->unix_ms && (age < -5000 || age > 5000))) {
    UnmapViewOfFile(panel);
    return false;
  }
  bool players=panel->player_elites==1;
  if (alpha_phase!=ALPHA_GAME) {
    UnmapViewOfFile(panel);
    return players;
  }
  HANDLE thread=CreateThread(NULL,0,a5_local_keys,panel,0,NULL);
  if (thread) CloseHandle(thread);
  else {
    plog("alpha5 local seat controls unavailable error=%lu",GetLastError());
    UnmapViewOfFile(panel);
  }
  return players;
}
