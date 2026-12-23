/* v0.5 keeps its builder, validation and wave scheduler. Intervene only
   at the three calls it makes to the offline host. No shared kit, slot or
   asset list is edited. The builder consumes the lists synchronously. */
R2_DECL(a5_host_kit); R2_DECL(a5_host_permission); R2_DECL(a5_host_deploy);
typedef struct {
  Addr kit,visual;
  BYTE special;
  Addr slots[10];
  struct {
    Addr unused[4],items;
    unsigned pad,count;
    Addr candidates[256];
  } slot[10];
} A5Selection;
static _Thread_local A5Selection a5_selection;
static struct {
  T5KitBuild build;
  LONG revision;
  unsigned world;
  bool checked;
} a5_pending[254];
static void (*a5_register)(Addr,unsigned,Addr,Addr);

static void a5_filter_slots(Addr player,unsigned bot,unsigned cls,Addr slots,unsigned count) {
  A5Selection *s=&a5_selection;
  for (unsigned i=0;i<count;++i) {
    Addr slot=spot_ptr(slots+i*8);
    Addr items=spot_ptr(slot+0x20);
    T5Pool pool={.bot=bot,.entries=items,.count=spot_int(items-4)};
    t5_filter(player,cls,i,&pool);
    s->slots[i]=slot;
    if (pool.entries==items) continue;
    /* The MSK reader follows slot+0x20 and reads an unsigned length at
       items-4. Each slot needs its own copy of the shared filter scratch. */
    s->slot[i].items=(Addr)s->slot[i].candidates;
    s->slot[i].count=pool.count;
    memcpy(s->slot[i].candidates,(void *)pool.entries,pool.count*sizeof(Addr));
    s->slots[i]=(Addr)&s->slot[i];
  }
}

/* The host has not changed RSP at the comparison. In the matching builder
   RBP = caller RSP + 0x100. All other calls go through unchanged. */
static A5Selection *a5_kit(Addr player,Addr team_asset,Addr team,const Addr *entry) {
  if (*entry!=repair_mod+a5m->ld_kit_caller || !t5_loadout_ready) return NULL;
  BYTE *frame=(BYTE *)(entry+1);
  unsigned bot=*(unsigned *)(frame+0x50),base=*(unsigned *)(frame+0x60);
  Addr rows=spot_ptr(team+0x28);
  if (bot>=ARRAYSIZE(a5_pending) || base>=4 || t5_owned(player)!=(int)bot ||
      *(Addr *)(frame+0x70)!=player || team_asset!=spot_ptr(team+0x18) ||
      !rows || spot_int(rows-4)-4u>28 || spot_ptr(player+0x1d18)) return NULL;
  __typeof__(*a5_pending) *pending=a5_pending+bot;
  if (pending->world==t5_epoch && pending->build.player==player && !pending->checked && pending->build.kit)
    t5_finish_kit(pending->build,0); /* A previous build failed before permission. */
  *pending=(__typeof__(*pending)){.build={.player=player,.bot=bot},.world=t5_epoch};
  T5KitBuild *outer=t5_building;
  t5_building=&pending->build;
  unsigned choice=t5_choose(player,bot,rows,base);
  t5_building=outer;
  pending->revision=t5_revision;
  unsigned cls=choice&255;
  Addr kit=spot_ptr(rows+8*cls);
  Addr slots=spot_ptr(spot_ptr(kit+0x50)+0x10);
  unsigned count=spot_int(slots-4);
  Addr visuals=elite_choices(kit,0x30);
  Addr visual=spot_ptr(visuals);
  if (!visual || spot_int(visuals-4)-1u>=128 || count-1u>=ARRAYSIZE(a5_selection.slots)) {
    t5_finish_kit(pending->build,0);
    pending->build.kit=0;
    pending->revision=-1;
    return NULL;
  }
  if (choice&0x100) t5_set_role(player,kit);
  if (cls!=base) {
    a5_register(player,bot,kit,visual);
    *(unsigned *)(repair_mod+a5m->data_bot_class+4*bot)=cls;
    *(unsigned *)(frame+0x60)=cls;
  }
  a5_selection.kit=kit;
  a5_selection.visual=visual;
  a5_selection.special=(choice&0x100)!=0;
  if (cls<4) {
    a5_filter_slots(player,bot,cls,slots,count);
    slots=(Addr)a5_selection.slots;
  }
  *(unsigned *)(frame+0x9c)=count;
  *(Addr *)(frame+0xf0)=slots;
  return &a5_selection;
}

/* This wave check is reached only after MSK accepted its complete build.
   Validate the final slots as well as filtering the candidate lists. A
   configuration change invalidates cached infantry before the next grant. */
static BYTE a5_permission(Addr controller,Addr player,Addr caller,BotSpawnPermission check) {
  if (caller!=repair_mod+a5m->ld_perm_caller || !t5_loadout_ready) return check(controller,player);
  int bot=t5_owned(player);
  if (bot<0 || spot_ptr(player+0x1d18)) return check(controller,player);
  __typeof__(*a5_pending) *p=a5_pending+bot;
  if (p->world==t5_epoch && p->build.player==player) {
    BYTE ok=p->revision==t5_revision;
    if (!p->checked) {
      unsigned offset=spot_int(t5_host+0x34a49b0);
      Addr begin=spot_ptr(player+offset+0x740),end=spot_ptr(player+offset+0x748);
      ok=ok && offset>=0x1de0 && offset<=0x4000 && begin && end>begin &&
         end-begin<=32*0x60 && (end-begin)%0x60==0 && t5_confirm(player,bot,begin,end);
      ok=t5_finish_kit(p->build,ok);
      p->checked=true;
    } else if (!ok) {
      t5_finish_kit(p->build,0);
    }
    if (!ok) {
      p->revision=-1;
      *(BYTE *)(repair_mod+a5m->data_bot_built+bot)=0;
      return 0;
    }
  }
  return t5_permission(controller,player,check);
}

static unsigned a5_deploy(Addr service,BYTE granted,Addr caller,T5Submit submit) {
  if (caller!=repair_mod+a5m->ld_dep_caller || granted!=1 || !t5_loadout_ready) return submit(service,granted);
  unsigned offset=spot_int(t5_host+0x34a7158);
  if (offset<0x1de0 || offset>0x4000) return submit(service,granted);
  Addr player=service-offset;
  int bot=t5_owned(player);
  if (bot<0) return submit(service,granted);
  uint64_t result=t5_infantry(service,player,bot,submit);
  /* A nonzero result returns to MSK's normal retry loop. The equipment
     cache was already invalidated by t5_rebuild at the bound point. */
  return result==T5_REBUILD ? 1 : (unsigned)result;
}

static bool a5_loadout_start(Addr mod,Addr host) {
  /* v0.5 verifies the first 12 bytes of all three functions at startup.
     Deployment also has an upstream entry callback which must run first. */
  GameplayHook hooks[]={
    {0xd561dd,9,1,"\x74\x19\x48\x89\x90\xb0\x1d\x00\x00",R2_VENEER(a5_host_kit),(Addr)a5_kit,{0xd561e6,0xd561f8},{0}},
    {0xd916e1,6,1,"\x48\x8b\xea\x48\x8b\xf1",R2_VENEER(a5_host_permission),(Addr)a5_permission,{0xd916e7},{0}},
    {0x1590dbc,8,1,"\x48\x8d\xac\x24\x50\xe9\xff\xff",R2_VENEER(a5_host_deploy),(Addr)a5_deploy,{0x1590dc4},{0}}
  };
  if (!t5_set_role ||
      !spot_bytes(mod+a5m->ld_frame,"\x49\x8d\xab\x28\xf4\xff\xff\x48\x81\xec\xc0\x0c\x00\x00",14) ||
      !spot_bytes(mod+a5m->ld_class_wr,a5m->ld_class_bytes,7) ||
      !spot_bytes(mod+a5m->ld_slots_const,"\xba\x0a\x00\x00\x00\x48\x89\x45\xf0",9) ||
      !spot_bytes(mod+a5m->ld_reg_call,a5m->ld_reg_bytes,5) ||
      !spot_bytes(mod+a5m->ld_kit_call,"\x48\x05\xd0\x61\xd5\x00\xff\xd0",8) ||
      !spot_bytes(mod+a5m->ld_slot_rd,a5m->ld_slot_rd_bytes,13) ||
      !spot_bytes(mod+a5m->ld_inv_40,"\x48\x8d\x8b\x40\x07\x00\x00",7) ||
      !spot_bytes(mod+a5m->ld_built_wr,a5m->ld_built_bytes,7) ||
      !spot_bytes(mod+a5m->ld_perm_call,"\x49\x81\xc0\xd0\x16\xd9\x00\x48\x8b\xc8\x41\xff\xd0",13) ||
      !spot_bytes(mod+a5m->ld_dep_chk,"\x48\x3b\x44\x24\x50\x0f\x85\xf9\x00\x00\x00",11) ||
      !spot_bytes(mod+a5m->ld_dep_call,"\x48\x05\xb0\x0d\x59\x01\xff\xd0\x44\x8b\xf0",11) ||
      !spot_bytes(host+0xd561d0,"\x48\x8b\xc1\x48\x8b\x89\xb0\x1d\x00\x00\x48\x3b\xd1",13) ||
      !spot_bytes(host+0xd916d0,"\x48\x89\x6c\x24\x18\x56\x48\x83\xec\x20\x80\xb9\xc0\x00\x00\x00\x00",17) ||
      !spot_bytes(host+0x1590db0,"\x40\x55\x56\x57\x41\x54\x41\x55\x41\x56\x41\x57",12) ||
      !spot_bytes(host+0x1590df9,"\x8b\x05\x59\x63\xf1\x01\x48\x8b\xf1\x48\x2b\xf0",12)) {
    plog("alpha5 loadout layout mismatch (%s)", a5m->label);
    return false;
  }
  a5_register=(void (*)(Addr,unsigned,Addr,Addr))(mod+a5m->fn_register);
  return gameplay_install(host,1,hooks,ARRAYSIZE(hooks),"alpha5 loadout");
}
