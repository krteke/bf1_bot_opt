/* RIP-local veneers copied into the proxy's RX page. All sites enter with aligned RSP. */
.intel_syntax noprefix
.text

.macro begin name
.global r2_\name, r2_\name\()_end, r2_\name\()_slots
r2_\name:
.endm
.macro slots name, count
r2_\name\()_slots:
.rept \count
    .quad 0
.endr
r2_\name\()_end:
.endm

.macro save
    push rax
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    sub rsp, 0x88
    movaps [rsp+0x20],xmm0
    movaps [rsp+0x30],xmm1
    movaps [rsp+0x40],xmm2
    movaps [rsp+0x50],xmm3
    movaps [rsp+0x60],xmm4
    movaps [rsp+0x70],xmm5
.endm
.macro restore keepflags=0
    movaps xmm0,[rsp+0x20]
    movaps xmm1,[rsp+0x30]
    movaps xmm2,[rsp+0x40]
    movaps xmm3,[rsp+0x50]
    movaps xmm4,[rsp+0x60]
    movaps xmm5,[rsp+0x70]
    .if \keepflags
        lea rsp,[rsp+0x88]
    .else
        add rsp,0x88
    .endif
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rax
.endm

/* ClientHorseHealthComponent already displayed the hit. Keep its original
   equal/unordered branch, then check the live SyncedGameSettings before
   submitting a client prediction. RAX is dead on both continuations. */
begin a5_horse_report
    ucomiss xmm7,xmm6
    je 1f
    mov rax,[rip+r2_a5_horse_report_slots]
    mov rax,[rax]
    test rax,rax
    jz 1f
    cmp byte ptr [rax+0x57],0
    je 1f
    jmp [rip+r2_a5_horse_report_slots+8]
1:  jmp [rip+r2_a5_horse_report_slots+16]
slots a5_horse_report,3

/* Alpha 5 host simulation. Preserve both arguments to the stock manager. */
begin a5_host_tick
    save
    call [rip+r2_a5_host_tick_slots]
    restore
    movaps xmm6,xmm1
    mov rdi,rcx
    jmp [rip+r2_a5_host_tick_slots+8]
slots a5_host_tick,2

/* This copy belongs to a live soldier that passed the game damage filter.
   R15 and R14 are the resolved source player and victim soldier. */
begin a5_host_hit
    mov r8,r15
    mov r9,r14
    call [rip+r2_a5_host_hit_slots]
    jmp [rip+r2_a5_host_hit_slots+8]
slots a5_host_hit,2

begin a5_host_hp
    save
    mov rcx,rsi
    call [rip+r2_a5_host_hp_slots]
    restore
    mov rax,rdi
    lea r11,[rsp+0xc0]
    jmp [rip+r2_a5_host_hp_slots+8]
slots a5_host_hp,2

/* ServerExplosionEntity has accepted its first activation. Keep both
   outgoing arguments and replay the two displaced stores. Also pass
   owner WeakPtr (R9) and UnlockAsset (RCX) for explosion tuning. */
begin a5_host_smoke
    save
    mov r8,r9
    mov r9,rcx
    mov rcx,rdi
    mov rdx,rsi
    call [rip+r2_a5_host_smoke_slots]
    restore
    mov [rsp+0x28],r8
    mov [rsp+0x30],r9
    jmp [rip+r2_a5_host_smoke_slots+8]
slots a5_host_smoke,2

/* ClientSoldierWeapon::ctor vtable assignment (0x13c9d30).
   RBX = ClientSoldierWeapon*, RSI = SoldierWeaponData*.
   slots[2] = ClientSoldierWeapon vtable (host + 0x2c72710). */
begin a5_client_weapon
    mov rax,[rip+r2_a5_client_weapon_slots+16]
    mov [rbx],rax
    save
    mov rcx,rbx
    mov rdx,rsi
    call [rip+r2_a5_client_weapon_slots]
    restore
    jmp [rip+r2_a5_client_weapon_slots+8]
slots a5_client_weapon,3

/* Only the verified MSK caller has this loadout frame. Its stack starts
   eight bytes above the return address. RDI, RBX and R12B are the kit,
   appearance and special-class flag consumed by the next host event. */
begin a5_host_kit
    mov r8,rsi
    mov r9,rsp
    sub rsp,0x38
    mov [rsp+0x20],rax
    mov [rsp+0x28],rdx
    mov [rsp+0x30],rcx
    mov rcx,rax
    call [rip+r2_a5_host_kit_slots]
    test rax,rax
    jz 1f
    mov rdi,[rax]
    mov rbx,[rax+8]
    mov r12b,[rax+16]
1:  mov rax,[rsp+0x20]
    mov rdx,[rsp+0x28]
    mov rcx,[rsp+0x30]
    add rsp,0x38
    cmp rdx,rcx
    je 2f
    mov [rax+0x1db0],rdx
    jmp [rip+r2_a5_host_kit_slots+8]
2:  jmp [rip+r2_a5_host_kit_slots+16]
slots a5_host_kit,3

/* The two entry sequences have saved, but not yet modified, their
   nonvolatile registers. Restore the incoming stack for the C handler.
   Recreate the native frame only when it calls the original function. */
begin a5_host_permission
    add rsp,0x28
    mov r8,[rsp]
    lea r9,[rip+1f]
    jmp [rip+r2_a5_host_permission_slots]
1:  mov [rsp+0x18],rbp
    push rsi
    sub rsp,0x20
    cmp byte ptr [rcx+0xc0],0
    mov rbp,rdx
    mov rsi,rcx
    jmp [rip+r2_a5_host_permission_slots+8]
slots a5_host_permission,2

begin a5_host_deploy
    add rsp,0x38
    mov r8,[rsp]
    lea r9,[rip+1f]
    jmp [rip+r2_a5_host_deploy_slots]
1:  push rbp
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    lea rbp,[rsp-0x16b0]
    jmp [rip+r2_a5_host_deploy_slots+8]
slots a5_host_deploy,2

/* Both native frames already reserve shadow space and save the argument
   registers below. The original return address is at RSP + 0x78. */
begin a5_host_name
    mov rbp,r8
    mov r14,rdx
    mov r13,rcx
    mov r9,[rsp+0x78]
    call [rip+r2_a5_host_name_slots]
    mov rcx,r13
    mov rdx,r14
    mov r8,rbp
    lea rax,[rsp+0x78]
    jmp [rip+r2_a5_host_name_slots+8]
slots a5_host_name,2

begin a5_host_driver
    mov ebp,r8d
    mov rsi,rdx
    mov rbx,rcx
    mov r9,[rsp+0x78]
    call [rip+r2_a5_host_driver_slots]
    test al,al
    jz 1f
    mov rcx,rbx
    mov rdx,rsi
    mov r8d,ebp
    jmp [rip+r2_a5_host_driver_slots+8]
1:  jmp [rip+r2_a5_host_driver_slots+16]
slots a5_host_driver,3

/* Three native game-mode handlers pass a manual switch flag in R8B.
   Give a verified human request the same path as an explicit transfer.
   Preserve the original flag for AI, initial assignments and other calls. */
.macro manual_switch site
    save
    mov rcx,rdx
    call [rip+r2_\site\()_slots]
    test al,al
    restore 1
    jz 1f
    mov r8b,1
1:
.endm
begin a5_team_a
    manual_switch a5_team_a
    movzx r15d,r9b
    movzx edi,r8b
    jmp [rip+r2_a5_team_a_slots+8]
slots a5_team_a,2

begin a5_team_b
    manual_switch a5_team_b
    movzx edi,r9b
    mov rcx,[rax+0x28]
    movzx ebx,r8b
    jmp [rip+r2_a5_team_b_slots+8]
slots a5_team_b,2

begin a5_team_c
    manual_switch a5_team_c
    movzx r12d,r9b
    movzx r14d,r8b
    jmp [rip+r2_a5_team_c_slots+8]
slots a5_team_c,2

/* Entry + 15. Only pushes and a local allocation precede this point.
   AL=2 means continue normally, including the nested native transfer. */
begin a5_team_request
    save
    mov r9,[rsp+0xc0+0x1a8]
    call [rip+r2_a5_team_request_slots]
    mov [rsp+0xb8],rax
    restore
    cmp al,2
    je 1f
    add rsp,0x1a8
    ret
1:  mov qword ptr [rsp+0x28],-2
    jmp [rip+r2_a5_team_request_slots+8]
slots a5_team_request,2

begin p1_call
    call [rip+r2_p1_call_slots]
    jmp [rip+r2_p1_call_slots+8]
slots p1_call,2

/* Phase 3: ServerVehicleHealthComponent::onDamage (0xd375b4, len=5, call 0xd339e0).
   RDI = attacker ServerPlayer*, R13 = DamageInfo*, R15 = ServerVehicleEntity*,
   XMM6 = post-armor damage (f32, >0 damage / <0 repair). */
begin a5_vehicle_dmg
    save
    mov rcx,rdi
    mov rdx,r13
    mov r8,r15
    movaps xmm3,xmm6
    call [rip+r2_a5_vehicle_dmg_slots]
    movaps xmm6,xmm0
    restore
    call [rip+r2_a5_vehicle_dmg_slots+8]
    jmp [rip+r2_a5_vehicle_dmg_slots+16]
slots a5_vehicle_dmg,3

/* Phase 3: ServerHorseHealthComponent::onDamage (0x15f4c1b, len=5, call 0x15f58d0).
   R9 = attacker ServerPlayer*, RDI = DamageInfo*, RSI = ServerHorseHealthComponent*,
   XMM1 = amount (f32). Overwrites saved XMM1 at [rsp+0x30] before restore. */
begin a5_horse_dmg
    save
    mov rcx,r9
    mov rdx,rdi
    mov r8,rsi
    movaps xmm3,xmm1
    call [rip+r2_a5_horse_dmg_slots]
    movaps [rsp+0x30],xmm0
    restore
    call [rip+r2_a5_horse_dmg_slots+8]
    jmp [rip+r2_a5_horse_dmg_slots+16]
slots a5_horse_dmg,3

/* Phase 3: ServerProjectileEntity::launch (0x1ad3be6, len=5, call 0xd85610).
   RBX = ServerProjectileEntity*, RSI = owner ServerPlayer*, RDI = LaunchParams*. */
begin a5_server_proj_launch
    save
    mov rcx,rbx
    mov rdx,rsi
    mov r8,rdi
    call [rip+r2_a5_server_proj_launch_slots]
    restore
    call [rip+r2_a5_server_proj_launch_slots+8]
    jmp [rip+r2_a5_server_proj_launch_slots+16]
slots a5_server_proj_launch,3

/* Phase 3: ClientBulletEntity::init tail (0x1b01f82, len=5, call 0xb6b790).
   R14 = ClientBulletEntity*. */
begin a5_client_bullet_init
    save
    mov rcx,r14
    call [rip+r2_a5_client_bullet_init_slots]
    restore
    call [rip+r2_a5_client_bullet_init_slots+8]
    jmp [rip+r2_a5_client_bullet_init_slots+16]
slots a5_client_bullet_init,3

/* Phase 3: CharacterPhysicsEntity::update multiplier copy (0xec7d32, len=13, cont 0xec7d3f).
   Replays movss xmm0,[rbx+0x180]; movss [rbp+0x60],xmm0, then scales [rbp+0x58..+0x60]. */
begin a5_char_physics_mult
    movss xmm0,dword ptr [rbx+0x180]
    movss dword ptr [rbp+0x60],xmm0
    save
    mov rcx,rbx
    lea rdx,[rbp+0x58]
    call [rip+r2_a5_char_physics_mult_slots]
    restore
    jmp [rip+r2_a5_char_physics_mult_slots+8]
slots a5_char_physics_mult,2
