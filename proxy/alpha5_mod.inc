/* Verified MSK Alpha v0.5 and v0.5.1 module-relative RVAs and anchor bytes.
   Host executable (bf1_no_drm.exe) is identical between v0.5 and v0.5.1. */
#define V05_ALPHA_DLL  "55bba39c8d76a5278f3f5536874038725fbd435aec51bbf4e14e31430f007e4d"
#define V051_ALPHA_DLL "bd896005008ddb8208ebb9294497e5da8b7edde101de45e9aa87d03d54635fa5"
#define V04_ALPHA_EXE  "9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373"

typedef struct {
  const char *label;
  /* Core host-base & roster anchors */
  unsigned host_base;
  unsigned roster_slots, roster_count, roster_reg, roster_tramp;
  const char *roster_count_bytes, *roster_tramp_bytes;
  /* Team menu */
  unsigned team_anchor, team_caller;
  /* Bot names */
  unsigned name_a, name_b, name_call, name_caller;
  /* Seats / dismount / vehicle claims */
  unsigned dismount_lea, dismount_call;
  const char *dismount_lea_bytes;
  unsigned drv_call[5];
  unsigned drv_caller[5];
  /* Loadout builder / permission / deploy */
  unsigned ld_frame, ld_class_wr, ld_slots_const, ld_reg_call, ld_kit_call;
  unsigned ld_slot_rd, ld_inv_40, ld_built_wr, ld_perm_call, ld_dep_chk, ld_dep_call;
  unsigned ld_kit_caller, ld_perm_caller, ld_dep_caller;
  const char *ld_class_bytes, *ld_reg_bytes, *ld_slot_rd_bytes, *ld_built_bytes;
  /* Aim & smoke sight */
  unsigned aim_firing, aim_axis, aim_fire, aim_read, aim_btn, aim_states;
  unsigned aim_tgt0, aim_tgt1, aim_angles, aim_submit;
  const char *aim_btn_bytes, *aim_states_bytes;
  unsigned smoke_lea, smoke_vt1, smoke_vt2, smoke_call;
  const char *smoke_lea_bytes, *smoke_call_bytes;
  /* MSK helper functions */
  unsigned fn_register, fn_position, fn_held, fn_leave, fn_squad;
  unsigned fn_hull, fn_veh_info, fn_sight;
  /* MSK data / BSS globals */
  unsigned data_bot_count, data_bot_players, data_bot_teams, data_local_id;
  unsigned data_mode_str, data_bot_class, data_bot_built, data_bot_inv;
  unsigned data_bot_inputs, data_bot_states, data_veh_count, data_veh_list;
  unsigned data_aim_err;
} A5ModLayout;

static const A5ModLayout a5_mod_v05 = {
  .label = "v0.5",
  .host_base = 0x4efab8,
  .roster_slots = 0xe9436, .roster_count = 0xe944f,
  .roster_reg = 0x21c70a, .roster_tramp = 0x1fda9f,
  .roster_count_bytes = "\x48\x8d\x4b\x10",
  .roster_tramp_bytes = "\xff\x15\x83\x1b\x2f\x00",
  .team_anchor = 0xd72cf, .team_caller = 0xd72e1,
  .name_a = 0xe9e41, .name_b = 0xe9e72, .name_call = 0xe9e8d, .name_caller = 0xe9e95,
  .dismount_lea = 0x1864de, .dismount_call = 0x19a98c,
  .dismount_lea_bytes = "\x48\x8d\x0d\xdb\xeb\x76\x07",
  .drv_call   = {0x1877ad, 0x1889ed, 0x19abd7, 0x19c1d9, 0xe4404},
  .drv_caller = {0x1877b5, 0x1889f5, 0x19abdf, 0x19c1e4, 0xe440d},
  .ld_frame = 0xe4eb7, .ld_class_wr = 0xe518e, .ld_slots_const = 0xe5205,
  .ld_reg_call = 0xe5289, .ld_kit_call = 0xe52ad, .ld_slot_rd = 0xe5669,
  .ld_inv_40 = 0xe6127, .ld_built_wr = 0xe6dd9, .ld_perm_call = 0xe6f40,
  .ld_dep_chk = 0xe788e, .ld_dep_call = 0xe78b7,
  .ld_kit_caller = 0xe52b5, .ld_perm_caller = 0xe6f4d, .ld_dep_caller = 0xe78bf,
  .ld_class_bytes = "\x89\x9c\x8a\xe0\x29\x8d\x07",
  .ld_reg_bytes = "\xe8\x02\x5c\xff\xff",
  .ld_slot_rd_bytes = "\x48\x03\x4d\xf0\xe8\x8e\x19\x14\x00\x48\x8d\x48\x20",
  .ld_built_bytes = "\x88\x84\x33\xe0\x21\xd0\x07",
  .aim_firing = 0x1de15f, .aim_axis = 0x1de34b, .aim_fire = 0x1de35f,
  .aim_read = 0x1df0c4, .aim_btn = 0x18d1d6, .aim_states = 0x1de3da,
  .aim_tgt0 = 0x1267c5, .aim_tgt1 = 0x126894, .aim_angles = 0x1de673,
  .aim_submit = 0x1dec15,
  .aim_btn_bytes = "\xba\x30\x85\xaf\x3c\x48\x8b\xcb\x48\x8b\x05\xd3\x28\x36\x00\x45\x33\xc0\x48\x05\x30\xbe\xcd\x00\xff\xd0",
  .aim_states_bytes = "\x48\x69\xf0\x10\x07\x00\x00\x48\x03\x35\x78\x10\xc0\x00",
  .smoke_lea = 0x1314f6, .smoke_vt1 = 0x13186a, .smoke_vt2 = 0x131882, .smoke_call = 0x1318aa,
  .smoke_lea_bytes = "\x48\x8d\x05\xe3\xde\xbe\x07",
  .smoke_call_bytes = "\x48\x8d\x88\xe0\x00\x00\x00\xe8\x4a\x57\x0f\x00",
  .fn_register = 0xdae90, .fn_position = 0xed7c0, .fn_held = 0x12a800,
  .fn_leave = 0x189f70, .fn_squad = 0xd22d0, .fn_hull = 0x7e3e0,
  .fn_veh_info = 0xee070, .fn_sight = 0xea2b0,
  .data_bot_count = 0x75b66dc, .data_bot_players = 0x75bfb00,
  .data_bot_teams = 0x75bd2d0, .data_local_id = 0x7c196d8,
  .data_mode_str = 0x75c13c0, .data_bot_class = 0x78d29e0,
  .data_bot_built = 0x7d021e0, .data_bot_inv = 0x7d1f3b0,
  .data_bot_inputs = 0x776f360, .data_bot_states = 0xddf460,
  .data_veh_count = 0x7c25dd0, .data_veh_list = 0x78f50c0,
  .data_aim_err = 0x3cec54,
};

static const A5ModLayout a5_mod_v051 = {
  .label = "v0.5.1",
  .host_base = 0x469708,
  .roster_slots = 0xecd78, .roster_count = 0xecd84,
  .roster_reg = 0x2209ba, .roster_tramp = 0x20162f,
  .roster_count_bytes = "\x49\x8d\x4d\x10",
  .roster_tramp_bytes = "\xff\x15\x5b\x77\x26\x00",
  .team_anchor = 0xda92f, .team_caller = 0xda941,
  .name_a = 0xed831, .name_b = 0xed862, .name_call = 0xed87d, .name_caller = 0xed885,
  .dismount_lea = 0x189ece, .dismount_call = 0x19e37c,
  .dismount_lea_bytes = "\x48\x8d\x0d\xcb\xd6\x5d\x07",
  .drv_call   = {0x18b19d, 0x18c3dd, 0x19e5c7, 0x19fbc9, 0xe7d44},
  .drv_caller = {0x18b1a5, 0x18c3e5, 0x19e5cf, 0x19fbd4, 0xe7d4d},
  .ld_frame = 0xe87f7, .ld_class_wr = 0xe8ace, .ld_slots_const = 0xe8b45,
  .ld_reg_call = 0xe8bc9, .ld_kit_call = 0xe8bed, .ld_slot_rd = 0xe8fa9,
  .ld_inv_40 = 0xe9a67, .ld_built_wr = 0xea719, .ld_perm_call = 0xea880,
  .ld_dep_chk = 0xeb1ce, .ld_dep_call = 0xeb1f7,
  .ld_kit_caller = 0xe8bf5, .ld_perm_caller = 0xea88d, .ld_dep_caller = 0xeb1ff,
  .ld_class_bytes = "\x89\x9c\x8a\xe0\x82\x71\x07",
  .ld_reg_bytes = "\xe8\x22\x59\xff\xff",
  .ld_slot_rd_bytes = "\x48\x03\x4d\xf0\xe8\x4e\x26\x14\x00\x48\x8d\x48\x20",
  .ld_built_bytes = "\x88\x84\x33\x20\x5d\xc4\x07",
  .aim_firing = 0x1e1b4f, .aim_axis = 0x1e1d3b, .aim_fire = 0x1e1d4f,
  .aim_read = 0x1e2ab4, .aim_btn = 0x190bc6, .aim_states = 0x1e1dca,
  .aim_tgt0 = 0x12a1b5, .aim_tgt1 = 0x12a284, .aim_angles = 0x1e2063,
  .aim_submit = 0x1e2605,
  .aim_btn_bytes = "\xba\x30\x85\xaf\x3c\x48\x8b\xcb\x48\x8b\x05\x33\x8b\x2d\x00\x45\x33\xc0\x48\x05\x30\xbe\xcd\x00\xff\xd0",
  .aim_states_bytes = "\x48\x69\xf0\x10\x07\x00\x00\x48\x03\x35\xc0\xf9\x91\x05",
  .smoke_lea = 0x134ee6, .smoke_vt1 = 0x13525a, .smoke_vt2 = 0x135272, .smoke_call = 0x13529a,
  .smoke_lea_bytes = "\x48\x8d\x05\xa3\x13\xb2\x07",
  .smoke_call_bytes = "\x48\x8d\x88\xe0\x00\x00\x00\xe8\x5a\x63\x0f\x00",
  .fn_register = 0xde4f0, .fn_position = 0xf11b0, .fn_held = 0x12e1f0,
  .fn_leave = 0x18d960, .fn_squad = 0xd5930, .fn_hull = 0x7f6c0,
  .fn_veh_info = 0xf1a60, .fn_sight = 0xedca0,
  .data_bot_count = 0x74fe660, .data_bot_players = 0x7522050,
  .data_bot_teams = 0x751e4b0, .data_local_id = 0x76f7be0,
  .data_mode_str = 0x75250c0, .data_bot_class = 0x77182e0,
  .data_bot_built = 0x7c45d20, .data_bot_inv = 0x7c56260,
  .data_bot_inputs = 0x75f9250, .data_bot_states = 0x5b01798,
  .data_veh_count = 0x7c45cbc, .data_veh_list = 0x77675a0,
  .data_aim_err = 0x3e3970,
};

static const A5ModLayout *a5m = &a5_mod_v05;
