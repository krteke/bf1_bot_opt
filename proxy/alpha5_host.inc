/* 5161504 offline host. MSK v0.5 code stays read-only. Only a solo or
   dedicated simulation owns the bot, seat and soldier callbacks. */
#include "alpha5_loadout.inc"
R2_DECL(a5_host_tick); R2_DECL(a5_host_hit); R2_DECL(a5_host_hp);
R2_DECL(a5_host_name); R2_DECL(a5_host_driver);
static _Thread_local float a5_before;
static Addr (*a5_copy)(Addr,const BYTE *);
static void (*a5_input)(Addr,Addr);
_Static_assert(sizeof(CrewSnapshot)==0x140,"Alpha 5 vehicle list stride");

static bool a5_team_ready,a5_seats_ready,a5_rules_ready;
static void a5_read_rules(const WCHAR *file) {
  const WCHAR *s=L"OfflineAI";
  if (!a5_rules_ready) return;
  sight_smoke=a5_smoke_ready && GetPrivateProfileIntW(s,L"smoke_sight",0,file)==1;
  sight_reaction_ms=(t5_features&T5_SIGHT) ? profile_uint_setting(file,s,L"shotgun_reaction_ms",0,800) : 0;
  if (sight_smoke) t5_features|=T5_SMOKE;
  else t5_features&=~T5_SMOKE;
  unsigned mask=t5_priority&~(T5_TEAMS|T5_SEATS);
  if (a5_team_ready && GetPrivateProfileIntW(s,L"TeamPriority",1,file)==1) mask|=T5_TEAMS;
  if (a5_seats_ready && GetPrivateProfileIntW(s,L"SeatPriority",1,file)==1) mask|=T5_SEATS;
  t5_priority=mask;
  t5_driver_delay=profile_uint_setting(file,s,L"DriverDelay",1500,5000);
  t5_global_driver=a5_seats_ready && t5_drive && GetPrivateProfileIntW(s,L"GlobalDriver",0,file)==1;
  t5_fixed_yield=a5_seats_ready && GetPrivateProfileIntW(s,L"FixedYield",0,file)==1;
  if (!(mask&T5_SEATS)) {
    t5_swap=(SeatRequest){0};
    t5_driver.due=0;
    if (alpha_server) for (unsigned i=0;i<ARRAYSIZE(t5_remote);i++) t5_remote[i].due=0;
  }
  t5_events=GetPrivateProfileIntW(s,L"observe_combat",0,file)==1;
  t5_reporting=GetPrivateProfileIntW(s,L"SampleMovement",0,file)==1;
  t5_extra_ms=profile_uint_setting(file,s,L"bot_extra_seconds",0,86400)*1000;
  if (t5_features&T5_CLAIM) {
    t5_grace=profile_uint_setting(file,s,L"vehicle_spawn_grace_ms",0,30000);
    bool active=t5_grace!=0;
    for (unsigned i=1;i<CLAIM_KINDS;i++) {
      claim_percent[i]=profile_uint_setting(file,s,claim_types[i].key,100,100);
      if (claim_percent[i]!=100) active=true;
    }
    claim_active=active;
  }
  plog("alpha5 rules team=%u seats=%u drive=%u fixed=%u delay=%u grace=%u respawn=%u smoke=%u reaction=%u",
       !!(mask&T5_TEAMS),!!(mask&T5_SEATS),t5_global_driver,t5_fixed_yield,t5_driver_delay,t5_grace,
       t5_extra_ms/1000,sight_smoke,sight_reaction_ms);
}

/* One timestamp and one settings read. Consuming the timestamp in a
   combat-only poll would prevent the loadout reader seeing the same edit. */
static void a5_settings(ULONGLONG now) {
  AcquireSRWLockExclusive(&elite_lock);
  t5_refresh(now);
  ReleaseSRWLockExclusive(&elite_lock);
}

static BYTE a5_manual(Addr player) {
  return (t5_priority&T5_TEAMS) && t5_active() && t5_is_human(player,0) &&
         playing_team(spot_int(player+0x1c34));
}

/* The first caller is MSK's menu. The others are the host's three mode
   handlers. Exclude automatic assignment and the transfer we issue here. */
static BYTE a5_menu(Addr service,Addr player,unsigned team,Addr caller) {
  if (caller!=repair_mod+a5m->team_caller && caller!=t5_host+0x14f9b32 &&
      caller!=t5_host+0x14f9d3f && caller!=t5_host+0x14f9fb1) return 2;
  if (service!=t5_host+0x3a06cf0 || !a5_manual(player) ||
      team!=3-spot_int(player+0x1c34)) return 2;
  return t5_team(service,player,team,1,1);
}

R2_DECL(a5_team_a); R2_DECL(a5_team_b); R2_DECL(a5_team_c); R2_DECL(a5_team_request);
static bool a5_team_start(Addr mod,Addr host) {
  GameplayHook hooks[]={
    {0x14f99ea,8,1,"\x45\x0f\xb6\xf9\x41\x0f\xb6\xf8",R2_VENEER(a5_team_a),(Addr)a5_manual,{0x14f99f2},{0}},
    {0x14f9bb9,12,1,"\x41\x0f\xb6\xf9\x48\x8b\x48\x28\x41\x0f\xb6\xd8",R2_VENEER(a5_team_b),(Addr)a5_manual,{0x14f9bc5},{0}},
    {0x14f9f11,8,1,"\x45\x0f\xb6\xe1\x45\x0f\xb6\xf0",R2_VENEER(a5_team_c),(Addr)a5_manual,{0x14f9f19},{0}},
    {0x158073f,9,1,"\x48\xc7\x44\x24\x28\xfe\xff\xff\xff",R2_VENEER(a5_team_request),(Addr)a5_menu,{0x1580748},{0}}
  };
  return spot_bytes(mod+a5m->team_anchor,"\x49\x8d\x8f\xf0\x6c\xa0\x03\x41\xb1\x01\x44\x8b\xc7\x49\x8b\xd4\xff\xd0",18) &&
    spot_bytes(host+0x14f9b28,"\xc6\x44\x24\x20\x01\xe8\xfe\x6b\x08\x00",10) &&
    spot_bytes(host+0x14f9d35,"\xc6\x44\x24\x20\x01\xe8\xf1\x69\x08\x00",10) &&
    spot_bytes(host+0x14f9fa7,"\xc6\x44\x24\x20\x01\xe8\x7f\x67\x08\x00",10) &&
    spot_bytes(host+0x1580730,"\x40\x55\x56\x57\x41\x56\x41\x57\x48\x81\xec\x80\x01\x00\x00",15) &&
    spot_bytes(host+0x158080a,"\x44\x38\xbc\x24\xd0\x01\x00\x00\x74\x1a\x8b\xd6",12) &&
    spot_bytes(host+0x15808ae,"\x48\x8b\xcb\xff\x90\xc0\x02\x00\x00\x8b\xd6\x48\x8b\xcf\xe8\x3f\x59\x7d\xff",19) &&
    gameplay_install(host,1,hooks,ARRAYSIZE(hooks),"alpha5 team");
}

static void a5_name(Addr manager,Addr player,char *text,Addr caller) {
  (void)manager;
  (void)player;
  if (caller!=repair_mod+a5m->name_caller || !(t5_priority&T5_NAMES)) return;
  unsigned bot=t5_bot_index(spot_ptr((Addr)text-8));
  if (bot<254) t5_name(text,24,bot+1);
}

static BYTE a5_driver(Addr player,Addr vehicle,unsigned seat,Addr caller) {
  if (seat || (!claim_active && t5_drive) || !t5_active()) return 1;
  Addr rel=caller-repair_mod;
  bool match=false;
  for (unsigned i=0;i<5;i++) if (rel==a5m->drv_caller[i]) { match=true; break; }
  if (!match) return 1;
  unsigned team=spot_int(player+0x1c34);
  if (!playing_team(team) || t5_owned(player)<0) return 1;
  enum ClaimKind kind=t5_model(vehicle);
  if (!t5_drive && t5_ground(kind)) return 0;
  if (!claim_active) return 1;
  Addr seats=spot_ptr(vehicle+0x1c0);
  /* Existing passengers use DriverDelay. A seat exchange must not restart
     the deployment grace period after the human has already boarded. */
  bool reserve=kind<CLAIM_MG && spot_ptr(player+0x1d38)!=vehicle;
  return !seats || t5_allowed(kind,team,vehicle,seats,reserve);
}

static void a5_tick(Addr manager) {
  Addr context=spot_ptr(t5_host+0x39c62e0);
  if (!context || manager!=spot_ptr(context+0x68) || spot_ptr(repair_mod+a5m->host_base)!=t5_host) return;
  ULONGLONG now=GetTickCount64();
  if (a5_player_enabled) a5_player_world(context,now);
  a5_settings(now);
  __atomic_add_fetch(&t5_list_epoch,1,__ATOMIC_RELAXED);
  Addr slots=spot_ptr(manager+0x2c0);
  unsigned count=spot_int(manager+0x10);
  if (!slots || !count || count>255) {
    if (alpha_server && t5_active()) t5_server_reset();
    t5_human=0;
    return;
  }
  t5_measure_gap(spot_enter(),GetCurrentThreadId());
  t5_handle_roster(manager,slots,count);
}

/* Called only at the soldier-specific game copy, after the game has
   resolved both identities. Never change the caller's shared hit record. */
static Addr a5_hit(Addr dest,const BYTE *hit,Addr attacker,Addr body) {
  _Alignas(16) BYTE local[0xd0];
  Addr health=dest-0x7d40;
  t5_pending_hit.frame=NULL;
  if (spot_ptr(health)!=t5_host+0x2cc65b0 || spot_ptr(body)!=t5_host+0x2c6c608 ||
      spot_ptr(spot_ptr(health+8))!=body) return a5_copy(dest,hit);
  const BYTE *use=t5_damage(hit,local,attacker,body);
  if (t5_pending_hit.frame==local) {
    memcpy(&a5_before,(void *)(health+0x20),sizeof a5_before);
    t5_pending_hit.frame=(const BYTE *)health;
  }
  return a5_copy(dest,use);
}
static void a5_hp(Addr health) {
  if (t5_pending_hit.frame!=(const BYTE *)health) return;
  float after;
  memcpy(&after,(void *)(health+0x20),sizeof after);
  t5_damage_result((const BYTE *)health,a5_before,after);
}

static void a5_fire(Addr player,Addr input) {
  a5_fire_at(player,input,GetTickCount64());
}
static void a5_submit(Addr player,Addr input) {
  a5_fire(player,input);
  a5_input(player,input);
}

static bool a5_host_start(Addr mod,Addr host,const WCHAR *file) {
  GameplayHook tick={0xd566d9,6,1,"\x0f\x28\xf1\x48\x8b\xf9",R2_VENEER(a5_host_tick),(Addr)a5_tick,{0xd566df},{0}};
  GameplayHook hit[]={
    {0x1585694,5,1,"\xe8\x37\x25\x7a\xff",R2_VENEER(a5_host_hit),(Addr)a5_hit,{0x1585699},{0}},
    {0x15859f1,11,1,"\x48\x8b\xc7\x4c\x8d\x9c\x24\xc0\x00\x00\x00",R2_VENEER(a5_host_hp),(Addr)a5_hp,{0x15859fc},{0}}
  };
  GameplayHook input={0xd56991,5,1,"\xe8\x7a\xcb\xf9\xff",R2_VENEER(p1_call),(Addr)a5_submit,{0xd56996},{0}};
  if (!spot_bytes(mod+a5m->roster_slots,"\x49\x8d\x8d\xc0\x02\x00\x00",7) ||
      !spot_bytes(mod+a5m->roster_count,a5m->roster_count_bytes,4) ||
      !spot_bytes(mod+a5m->roster_reg,"\x48\x81\xc1\xc0\x66\xd5\x00",7) ||
      !spot_bytes(mod+a5m->roster_tramp,a5m->roster_tramp_bytes,6)) {
    plog("alpha5 host roster layout mismatch (%s)", a5m->label);
    return false;
  }
  repair_mod=mod;
  wcscpy(t5_file,file);
  t5_setup_priority(mod,host,file);
  a5_settings(GetTickCount64());
  const WCHAR *s=L"OfflineAI";
  a5_seats_ready=spot_bytes(host+0xd48d60,"\x48\x8b\xc4\x41\x56\x48\x83\xec\x70",9) &&
    spot_bytes(host+0xd4e140,"\x48\x8b\xc4\x41\x56\x48\x83\xec\x70",9) &&
    spot_bytes(mod+a5m->fn_leave,"\x48\x89\x5c\x24\x08\x57\x48\x83\xec\x20",10);
  if (!a5_seats_ready) t5_priority&=~T5_SEATS;
  else if (spot_bytes(mod+a5m->dismount_lea,a5m->dismount_lea_bytes,7) &&
           spot_bytes(mod+a5m->dismount_call,"\x48\x05\x40\xe1\xd4\x00",6))
    a5_dismount=(BYTE (*)(Addr,BYTE,BYTE))(host+0xd4e140);
  a5_copy=(Addr (*)(Addr,const BYTE *))(host+0xd27bd0);
  a5_input=(void (*)(Addr,Addr))(host+0xcf3510);
  if (!gameplay_install(host,1,&tick,1,"alpha5 roster")) return false;
  repair_mod=mod;
  if (GetPrivateProfileIntW(s,L"ElitePlayers",1,file)==1 &&
      !a5_player_start(host,!alpha_server,true))
    plog("alpha5 player_elite stage=unavailable host layout or installation failed");
  a5_team_ready=a5_team_start(mod,host);
  if (!a5_team_ready) {
    plog("alpha5 team layout mismatch");
    t5_priority&=~T5_TEAMS;
  }
  repair_mod=mod;
  t5_loadout_ready=a5_loadout_start(mod,host);
  repair_mod=mod;
  /* Both entries belong to MSK's startup table. Wait until the native
     frame and nonvolatile saves are in place before inspecting arguments. */
  GameplayHook name={0xd46253,9,1,"\x49\x8b\xe8\x4c\x8b\xf2\x4c\x8b\xe9",R2_VENEER(a5_host_name),(Addr)a5_name,{0xd4625c},{0}};
  if ((t5_priority&T5_NAMES) &&
      (!spot_bytes(host+0xd46230,"\x48\x8b\xc4\x48\x89\x50\x10\x56\x57\x41\x55\x41\x56\x41\x57\x48\x83\xec\x50",19) ||
       !spot_bytes(mod+a5m->name_a,"\x48\x89\x45\xb0",4) ||
       !spot_bytes(mod+a5m->name_b,"\x4c\x8d\x45\xb8",4) ||
       !spot_bytes(mod+a5m->name_call,"\x48\x05\x30\x62\xd4\x00\xff\xd0",8) ||
       !gameplay_install(host,1,&name,1,"alpha5 names"))) t5_priority&=~T5_NAMES;
  repair_mod=mod;
  GameplayHook driver={0xd48d81,9,1,"\x41\x8b\xe8\x48\x8b\xf2\x48\x8b\xd9",R2_VENEER(a5_host_driver),(Addr)a5_driver,{0xd48d8a,0xd48d94},{0}};
  bool vehicles=a5_seats_ready && spot_bytes(mod+a5m->fn_hull,"\x48\x89\x5c\x24\x08\x48\x89\x6c\x24\x10",10) &&
    spot_bytes(mod+a5m->drv_call[0],"\x48\x05\x60\x8d\xd4\x00\xff\xd0",8) &&
    spot_bytes(mod+a5m->drv_call[1],"\x48\x05\x60\x8d\xd4\x00\xff\xd0",8) &&
    spot_bytes(mod+a5m->drv_call[2],"\x48\x05\x60\x8d\xd4\x00\xff\xd0",8) &&
    spot_bytes(mod+a5m->drv_call[3],"\x48\x05\x60\x8d\xd4\x00\x45\x8b\xc6\xff\xd0",11) &&
    spot_bytes(mod+a5m->drv_call[4],"\x44\x8b\x47\x20\x49\x8b\xcf\xff\xd0",9) &&
    gameplay_install(host,1,&driver,1,"alpha5 driver");
  repair_mod=mod;
  bool damage=spot_bytes(host+0x1585675,"\x48\x8b\x46\x08\x4c\x8b\x30",7) &&
    spot_bytes(host+0xd27bd0,"\x48\x89\x5c\x24\x08\x57\x48\x83\xec\x20",10) &&
    gameplay_install(host,1,hit,ARRAYSIZE(hit),"alpha5 soldier");
  repair_mod=mod;
  a5_position=(BYTE (*)(Addr,SpotVec *))(mod+a5m->fn_position);
  a5_held=(Addr (*)(Addr))(mod+a5m->fn_held);
  a5_read_action=(float (*)(Addr,unsigned))(host+0xcd86c0);
  a5_write_axis=(void (*)(Addr,unsigned,float))(host+0xcdc080);
  a5_write_button=(void (*)(Addr,unsigned,BYTE))(host+0xcdbe30);
  a5_write_yaw=(void (*)(Addr,float))(host+0x14276f0);
  bool aim=spot_bytes(mod+a5m->aim_firing,"\x88\x8c\x1f\x0a\x07\x00\x00",7) &&
    spot_bytes(mod+a5m->aim_axis,"\x48\x05\x80\xc0\xcd\x00",6) &&
    spot_bytes(mod+a5m->aim_fire,"\x40\x84\xf6\x74\x05\x0f\x28\xd6\xeb\x04\x41\x0f\x28\xd7\xba\x30\x85\xaf\x3c\x48\x8b\xcb\xff\xd0",24) &&
    spot_bytes(mod+a5m->aim_read,"\x49\x81\xc0\xc0\x86\xcd\x00\xba\x30\x85\xaf\x3c\x48\x8b\x4d\x18\x41\xff\xd0",19) &&
    spot_bytes(mod+a5m->aim_btn,a5m->aim_btn_bytes,26) &&
    spot_bytes(host+0xcd86c0,"\x40\x53\x48\x83\xec\x10\x4c\x8b\x15\x6b\x12\xc5\x02",13) &&
    spot_bytes(host+0xcdc080,"\x40\x53\x48\x83\xec\x30\x4c\x8b\x15\xab\xd8\xc4\x02",13) &&
    spot_bytes(host+0xcdbe30,"\x40\x57\x48\x83\xec\x10\x4c\x8b\x1d\xfb\xda\xc4\x02",13) &&
    spot_bytes(mod+a5m->fn_held,"\x40\x53\x48\x83\xec\x20\x48\x81\xc1\xe0\x08\x00\x00",13) &&
    spot_bytes(mod+a5m->aim_states,a5m->aim_states_bytes,14) &&
    spot_bytes(mod+a5m->aim_tgt0,"\x4a\x8b\x8c\x36\xd8\x04\x00\x00",8) &&
    spot_bytes(mod+a5m->aim_tgt1,"\x4a\x8b\x8c\x36\xe0\x04\x00\x00",8) &&
    spot_bytes(mod+a5m->fn_position,"\x48\x89\x5c\x24\x18\x57\x48\x83\xec\x70",10) &&
    spot_bytes(mod+a5m->aim_angles,"\xf3\x41\x0f\x11\xb4\x24\xf0\x04\x00\x00",10) &&
    spot_bytes(mod+a5m->aim_submit,"\x48\x05\x50\x69\xd5\x00",6) &&
    spot_bytes(host+0x14276f0,"\xf3\x0f\x11\x89\xf4\x00\x00\x00\xc3",9) &&
    spot_bytes(host+0xcf3510,"\x48\x8b\xc1\x8b\x0d\x33\x64\xc3\x02",9) &&
    gameplay_install(host,1,&input,1,"alpha5 firing");
  repair_mod=mod;
  GameplayHook smoke={0xd2e4d9,10,1,"\x4c\x89\x44\x24\x28\x4c\x89\x4c\x24\x30",
    R2_VENEER(a5_host_smoke),(Addr)a5_detonate,{0xd2e4e3},{0}};
  a5_smoke_ready=aim && spot_bytes(mod+a5m->smoke_lea,a5m->smoke_lea_bytes,7) &&
    spot_bytes(mod+a5m->smoke_vt1,"\x48\x8d\x8b\xb8\xe6\xc6\x02\x48\x3b\xc1",10) &&
    spot_bytes(mod+a5m->smoke_vt2,"\x48\x8d\x8b\xc8\xbc\xdf\x02\x48\x3b\xc1",10) &&
    spot_bytes(mod+a5m->smoke_call,a5m->smoke_call_bytes,12) &&
    spot_bytes(host+0x13b1e79,"\x48\x8b\x41\x30\x48\x8b\x80\xb8\x00\x00\x00\x48\x89\x44\x24\x60",16) &&
    spot_bytes(host+0x13b21e0,"\x4c\x89\x74\x24\x50",5) &&
    spot_bytes(host+0x13b2228,"\x4c\x8b\xcb\x48\x8d\x55\xb0\x48\x8b\x4c\x24\x60\xe8\x47\xc2\x97\xff",17) &&
    spot_bytes(host+0xd2e4bb,"\x48\x8b\xb5\xf0\x00\x00\x00",7) &&
    spot_bytes(host+0xd2e4c2,"\x0f\xb6\x87\x3c\x01\x00\x00\xa8\x02\x0f\x85\x4c\x02\x00\x00\x0c\x02\x88\x87\x3c\x01\x00\x00",23) &&
    spot_bytes(host+0xd2e669,"\x48\x8b\x47\x28",4) && spot_bytes(host+0xd2e69c,"\x0f\x28\x57\x40",4) &&
    gameplay_install(host,1,&smoke,1,"alpha5 smoke");
  repair_mod=mod;
  t5_features=(damage ? T5_HIT : 0)|(aim ? T5_SIGHT : 0)|(t5_loadout_ready ? T5_WAIT : 0)|
              (vehicles ? T5_CLAIM : 0);
  a5_rules_ready=true;
  a5_read_rules(file);
  if (alpha_server) t5_open_panel();
  plog("alpha5 host roster=1 damage=%u aim=%u seats=%u panel=%u giant=%u loadout=%u cavalry=%u vehicles=%u names=%u smoke=%u reaction=%u team_hook=%u smoke_hook=%u",damage,aim,
       (t5_priority&T5_SEATS)!=0,t5_panel!=NULL,a5_dismount!=NULL && (t5_priority&T5_SEATS),
       t5_loadout_ready,aim,vehicles,(t5_priority&T5_NAMES)!=0,sight_smoke,sight_reaction_ms,a5_team_ready,a5_smoke_ready);
  return true;
}
