/* v0.5 simulation only. Match the equipped asset to its live projectile.
   The projectile and its ExplosionEntityData need not have asset names. */
R2_DECL(a5_host_smoke);
static BYTE (*a5_position)(Addr,SpotVec *);
static Addr (*a5_held)(Addr);
static float (*a5_read_action)(Addr,unsigned);
static void (*a5_write_axis)(Addr,unsigned,float);
static void (*a5_write_button)(Addr,unsigned,BYTE);
static void (*a5_write_yaw)(Addr,float);
enum { A5_FIRE=0x3caf8530 };
enum { A5_CLEAR,A5_SMOKE,A5_FIRST,A5_PAUSE,A5_SHOTGUN,A5_RIDER,A5_REASONS };
static volatile LONG a5_pressed,a5_stopped[A5_REASONS],a5_failed,a5_clouds,a5_crossings;
static struct { Addr projectile,explosion; } a5_types[16];
static unsigned a5_type_count;
static bool a5_smoke_ready;

typedef struct {
  Addr soldier,target,primary;
  unsigned world;
  LONG revision;
  ULONGLONG last,acquired,hidden_until,started,last_shot;
  float yaw,pitch;
  bool aimed,shotgun,tracking;
} A5Track;
static A5Track a5_tracks[254];

static void a5_reset_stats(void) {
  InterlockedExchange(&a5_pressed,0);
  InterlockedExchange(&a5_failed,0);
  InterlockedExchange(&a5_clouds,0);
  InterlockedExchange(&a5_crossings,0);
  for (unsigned i=1;i<A5_REASONS;i++) InterlockedExchange(a5_stopped+i,0);
}

static void a5_report_sight(void) {
  AcquireSRWLockShared(&sight_lock);
  unsigned types=a5_type_count;
  ReleaseSRWLockShared(&sight_lock);
  plog("alpha5 sight trigger=%ld types=%u clouds=%ld crossed=%ld smoke=%ld first=%ld pause=%ld shotgun=%ld rider=%ld failed=%ld",
       a5_pressed,types,a5_clouds,a5_crossings,a5_stopped[A5_SMOKE],a5_stopped[A5_FIRST],
       a5_stopped[A5_PAUSE],a5_stopped[A5_SHOTGUN],a5_stopped[A5_RIDER],a5_failed);
}

static Addr a5_weapon(Addr soldier,unsigned slot) {
  Addr component=spot_ptr(soldier+0x8e0),bounds[2];
  if (spot_ptr(component)!=t5_host+0x2c69858 || !spot_read(component+0x7c0,bounds,sizeof bounds) ||
      !bounds[0] || bounds[1]<bounds[0]+8*(slot+1) || bounds[1]-bounds[0]>0x200) return 0;
  Addr weapon=spot_ptr(bounds[0]+slot*8);
  return spot_ptr(weapon)==t5_host+0x2c6e6b8 ? weapon : 0;
}

static void a5_register_smoke(Addr body,unsigned slot) {
  Addr weapon=a5_weapon(body,slot);
  Addr firing=spot_ptr(spot_ptr(weapon+0x288)+0x2f0);
  if (spot_ptr(firing)!=t5_host+0x2dfbcc8) return;
  Addr data=spot_ptr(spot_ptr(firing+0x130)+0x10);
  Addr projectile=spot_ptr(data+0xe0),explosion=spot_ptr(projectile+0xb8);
  if (!projectile || !explosion) return;
  AcquireSRWLockExclusive(&sight_lock);
  unsigned i=0;
  while (i<a5_type_count && a5_types[i].projectile!=projectile) ++i;
  if (i<ARRAYSIZE(a5_types)) {
    a5_types[i]=(__typeof__(*a5_types)){projectile,explosion};
    if (i==a5_type_count) ++a5_type_count;
  }
  ReleaseSRWLockExclusive(&sight_lock);
}

/* The human selection is in the server's 96-byte inventory rows. MSK
   additionally keeps the final AI assets in a 128-byte row per bot. */
static void a5_inventory(Addr player,Addr body,int bot) {
  if (!body) return;
  unsigned offset=spot_int(t5_host+0x34a49b0);
  Addr bounds[2];
  unsigned count=0;
  if (offset>=0x1de0 && offset<=0x4000 && spot_read(player+offset+0x740,bounds,sizeof bounds) &&
      bounds[0] && bounds[1]>bounds[0] && bounds[1]-bounds[0]<=32*0x60 && !((bounds[1]-bounds[0])%0x60))
    count=(unsigned)((bounds[1]-bounds[0])/0x60);
  static const unsigned slots[]={6,2,5};
  for (unsigned i=0;i<ARRAYSIZE(slots);i++) {
    unsigned slot=slots[i];
    Addr asset=slot<count ? spot_ptr(bounds[0]+slot*0x60+8) : 0;
    if (!asset && bot>=0) asset=spot_ptr(repair_mod+a5m->data_bot_inv+bot*0x80+slot*8);
    if (asset && sight_asset_contains(asset,"smoke")) a5_register_smoke(body,slot);
  }
}

static void a5_detonate(Addr entity,Addr source) {
  if (!sight_smoke || !t5_active()) return;
  Addr data=spot_ptr(entity+0x28),projectile=source ? spot_ptr(source+0x30) : 0;
  bool known=false;
  AcquireSRWLockShared(&sight_lock);
  for (unsigned i=0;i<a5_type_count;i++) {
    if (a5_types[i].explosion==data && (!projectile || projectile==a5_types[i].projectile)) {
      known=true;
      break;
    }
  }
  ReleaseSRWLockShared(&sight_lock);
  if (!known && !(data && projectile && spot_ptr(projectile+0xb8)==data &&
        (sight_asset_contains(projectile,"smoke") || sight_asset_contains(data,"smoke")))) return;
  SpotVec center;
  if (!spot_read(entity+0x40,&center,sizeof center) ||
      !isfinite(center.x) || !isfinite(center.y) || !isfinite(center.z)) return;
  sight_cloud_at(center,GetTickCount64(),0);
  InterlockedIncrement(&a5_clouds);
}

/* MSK supplies the view in input+4f0. Bit 0 at +4d0 means it supplied
   angles. Only the action API reports whether the trigger is pressed. */
static void a5_release_trigger(Addr input,unsigned reason) {
  a5_write_axis(input,A5_FIRE,0.0f);
  a5_write_button(input,A5_FIRE,0);
  if (a5_read_action(input,A5_FIRE)==0) InterlockedIncrement(a5_stopped+reason);
  else InterlockedIncrement(&a5_failed);
}

static bool a5_shotgun(A5Track *track,unsigned bot) {
  Addr asset=t5_primary[bot];
  if (!asset) asset=spot_ptr(repair_mod+a5m->data_bot_inv+bot*0x80);
  if (asset!=track->primary) {
    track->primary=asset;
    track->shotgun=asset && sight_asset_contains(asset,"/Shotguns/");
  }
  if (!track->shotgun) return false;
  Addr primary=a5_weapon(track->soldier,0);
  return primary && a5_held(track->soldier)==primary;
}

static void a5_follow(A5Track *track,T5Command *cmd,ULONGLONG dt,unsigned boost,bool hold) {
  if (track->aimed && hold) {
    cmd->yaw=track->yaw;
    cmd->pitch=track->pitch;
    return;
  }
  if (track->aimed && boost && dt<500) {
    /* Shortest turn across the 0/2pi seam. Keep spread out of the
       tracking state so repeated frames cannot accumulate aim error. */
    const float turn=6.28318530718f;
    float delta=remainderf(cmd->yaw-track->yaw,turn);
    float mix=dt/(dt+boost*0.72f);
    float limit=(float)dt*0.006f;
    cmd->yaw=track->yaw+fmaxf(-limit,fminf(limit,delta*mix));
    if (cmd->yaw<0) cmd->yaw+=turn;
    else if (cmd->yaw>=turn) cmd->yaw-=turn;
    cmd->pitch=track->pitch+fmaxf(-limit,fminf(limit,(cmd->pitch-track->pitch)*mix));
  }
  track->yaw=cmd->yaw;
  track->pitch=cmd->pitch;
  track->aimed=true;
}

static unsigned a5_target(A5Track *track,Addr state,unsigned bot,T5Command *cmd,bool view,ULONGLONG now) {
  Addr pair[2];
  bool target=spot_read(state+0x4d8,pair,sizeof pair) && pair[0] && pair[1] &&
              spot_ptr(pair[0]+0x1d18)==pair[1];
  Addr mount=target ? spot_ptr(pair[0]+0x1d38) : 0;
  bool riding=mount && mount!=pair[1];
  bool smoke=sight_smoke && now<__atomic_load_n(&sight_live_until,__ATOMIC_RELAXED);
  unsigned pct=__atomic_load_n(&t5_aim_percent,__ATOMIC_RELAXED);
  unsigned boost=pct>100 && __atomic_load_n(&t5_aim_boost,__ATOMIC_RELAXED) ? pct-100 : 0;
  ULONGLONG dt=now-track->last;
  track->last=now;
  if (dt>500) track->aimed=track->tracking=false;
  bool engage=target || cmd->fire;
  Addr body=target ? pair[1] : 0;
  if (!track->tracking || track->target!=body) {
    track->target=body;
    track->acquired=now;
    track->started=0;
    if (target) track->hidden_until=0;
  }
  track->tracking=engage;
  bool reaction=target && cmd->fire && now-track->acquired<sight_reaction_ms &&
                t5_is_human(pair[0],body) && a5_shotgun(track,bot);
  SpotVec origin,pos;
  float distance=0;
  bool sampled=target && (riding || smoke || reaction) && a5_position(body,&pos);
  bool located=(sampled || (smoke && cmd->fire && (view || track->aimed))) && a5_position(track->soldier,&origin);
  if (located && sampled) {
    float dy=pos.y-origin.y;
    distance=sqrtf(distance_xz2(origin,pos)+dy*dy);
  }
  if (smoke && located) {
    origin.y++;
    SpotVec end=origin;
    if (sampled) {
      end=pos;
      end.y++;
    } else {
      /* An already queued shot can outlive its target. Use the actual
         view ray in this case only, never a stale target pointer. */
      float yaw=view ? cmd->yaw : track->yaw,pitch=view ? cmd->pitch : track->pitch;
      float horizontal=60*cosf(pitch);
      end.x-=horizontal*sinf(yaw);
      end.z+=horizontal*cosf(yaw);
      end.y+=60*sinf(pitch);
    }
    if (sight_obscured(origin,end,now)) {
      track->hidden_until=now+180;
      track->acquired=now;
      track->started=0;
      InterlockedIncrement(&a5_crossings);
    }
  }
  unsigned reason=A5_CLEAR;
  if (sight_smoke && now<track->hidden_until) reason=A5_SMOKE;
  else if (reaction && located && sampled && distance<=8) reason=A5_SHOTGUN;
  else if (engage && boost) {
    unsigned seed=bot_choice_hash(bot+1+257u*t5_epoch);
    unsigned delay=boost*(140+seed%81)/100;
    if (now-track->acquired<delay) reason=A5_FIRST;
    else if (cmd->fire) {
      if (!track->started || now-track->last_shot>500) track->started=now;
      track->last_shot=now;
      unsigned burst=650-boost+seed%151,pause=boost*3/2;
      if ((now-track->started)%(burst+pause)>=burst) reason=A5_PAUSE;
    }
  }
  /* Track visible riders during reaction time, but count an actual aim
     correction only for an input that will reach the weapon. */
  if (riding && reason!=A5_SMOKE &&
      !t5_cavalry(pair[0],body,bot,sampled ? &pos : NULL,cmd->fire && !reason ? cmd : NULL,distance,now) &&
      !reason) reason=A5_RIDER;
  if (view) a5_follow(track,cmd,dt,engage ? boost : 0,reason==A5_SMOKE || reason==A5_RIDER);
  return reason;
}

static void a5_fire_at(Addr player,Addr input,ULONGLONG now) {
  int i=t5_owned(player);
  if (i<0 || !t5_active() || input!=repair_mod+a5m->data_bot_inputs+(Addr)i*0x1000) return;
  Addr soldier=spot_ptr(player+0x1d18);
  if (!soldier || t5_mounted(player)) return;
  Addr states=spot_ptr(repair_mod+a5m->data_bot_states);
  Addr state=states+(Addr)i*0x710;
  BYTE firing;
  if (!states || !spot_read(state+0x70a,&firing,1)) return;
  float *angles=(float *)(input+0x4f0);
  bool view=(spot_int(input+0x4d0)&1) && isfinite(angles[0]) && isfinite(angles[1]);
  float pressed=a5_read_action(input,A5_FIRE);
  bool fire=pressed>0 && isfinite(pressed);
  if (fire && firing!=1) {
    /* The same input also operates tools. A held primary or secondary
       can still have a queued shot after the intent byte was cleared. */
    Addr held=a5_held(soldier);
    if (!held || (held!=a5_weapon(soldier,0) && held!=a5_weapon(soldier,1))) return;
  }
  A5Track *track=a5_tracks+i;
  LONG revision=__atomic_load_n(&t5_revision,__ATOMIC_RELAXED);
  if (track->soldier!=soldier || track->world!=t5_epoch || track->revision!=revision)
    *track=(A5Track){.soldier=soldier,.world=t5_epoch,.revision=revision};
  T5Command command={.fire=fire,.yaw=angles[0],.pitch=angles[1]};
  if (view) InterlockedIncrement(&t5_aim_calls);
  if (firing==1) InterlockedIncrement(&t5_aim_ready);
  unsigned reason=a5_target(track,state,(unsigned)i,&command,view,now);
  if (fire) {
    InterlockedIncrement(&a5_pressed);
    if (reason) a5_release_trigger(input,reason);
    else if (view) t5_spread_command(&command,(unsigned)i,now);
    else InterlockedIncrement(&t5_firing);
  }
  if (!view || (angles[0]==command.yaw && angles[1]==command.pitch)) return;
  angles[0]=command.yaw;
  angles[1]=command.pitch;
  unsigned offset=spot_int(t5_host+0x34a5320);
  if (offset && offset<=0x1000-0x100) a5_write_yaw(input+offset,command.yaw);
  InterlockedIncrement(&t5_aim_adjusted);
}
