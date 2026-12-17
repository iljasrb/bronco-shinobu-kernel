# bronco panel bring-up

Input to milestone M3 (panel driver). Everything here was read out of this tree:
the vendor 5.10 display DTS under `kernel-devicetrees/qcom/display/display/`,
the upstream panel drivers already in `linux-mainline/drivers/gpu/drm/panel/`,
and the SoC nodes in `linux-mainline/arch/arm64/boot/dts/qcom/sm8450.dtsi`.
Where a claim could not be confirmed from a file in the tree it is marked
**unconfirmed**. The vendor display *driver* source is not in this repository,
so anything that depends on how the vendor driver interprets a DT property is
inference, not fact.

Two corrections to how `docs/mainline/roadmap.md` described this panel when this
was written, both established below:

| Roadmap claim | What the DTS actually says |
|---|---|
| "DSC 144 Hz **command** mode" | Both parts are `qcom,mdss-dsi-panel-type = "dsi_video_mode"`. Video mode, not command mode. No TE pin is needed, and the DPU drives a continuous stream. |
| "Two SKUs: Tianma NT37703 and CSOT VTDR6115" | Right about the two *parts*, but each part exists in three DT variants (`v0`, `v1`, `v2`), and the tree does not say which SKU got which variant. See §1. |

## 1. Panel parts

### 1.1 What is included for bronco

`cape-sde-display-bronco-evb1-overlay.dts` is the only bronco display overlay in
the tree, and it pulls in one file:

```
cape-sde-display-bronco-evb1-overlay.dts
└── cape-sde-display-bronco-common.dtsi            (2 lines, only an #include)
    └── cape-sde-display-bronco-common-base.dtsi   (524 lines, everything)
        ├── cape-sde-display-pinctrl.dtsi
        ├── dsi-panel-mot-dummy-qhd-video.dtsi
        ├── dsi-panel-mot-csot-vtdr6115-655-1080x2400-dsc-video-common.dtsi
        ├── dsi-panel-mot-csot-vtdr6115-655-1080x2400-dsc-video-144hz-common.dtsi
        ├── dsi-panel-mot-csot-vtdr6115-655-1080x2400-dsc-video-144hz-common-v1.dtsi
        ├── dsi-panel-mot-tianma-nt37703-655-1080x2400-dsc-video-144hz-common.dtsi
        ├── dsi-panel-mot-tianma-nt37703-655-1080x2400-dsc-video-144hz-common-v1.dtsi
        └── dsi-panel-mot-tianma-nt37703-655-1080x2400-dsc-video-144hz-common-v2.dtsi
```

That is 6 panel nodes in 2 part families, 3 variants each:

| Phandle | DT node name | `qcom,mdss-dsi-panel-name` | `qcom,mdss-dsi-panel-supplier` | Init sequence file |
|---|---|---|---|---|
| `mot_csot_vtdr6115_655_1080x2400_dsc_vid` | `qcom,mdss_dsi_mot_csot_vtdr6115_655_1080x2400_dsc_vid` | `mipi_mot_vid_csot_1080p_dsc_655_144hz` | `csot` | `…-dsc-video-common.dtsi` |
| `mot_csot_vtdr6115_655_1080x2400_dsc_vid_144hz` | `…_dsc_vid_144hz` | `mipi_mot_vid_csot_1080p_dsc_655_144hz` | `csot` | `…-dsc-video-144hz-common.dtsi` |
| `mot_csot_vtdr6115_655_1080x2400_dsc_vid_144hz_v1` | `…_dsc_vid_144hz_v1` | `mipi_mot_vid_csot_1080p_dsc_655_144hz` | `csot` | `…-dsc-video-144hz-common-v1.dtsi` |
| `mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz` | `…_tm_nt37703_…_dsc_vid_144hz` | `mipi_mot_vid_tianma_1080p_dsc_655_144hz` | `tianma` | `…-dsc-video-144hz-common.dtsi` |
| `mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz_v1` | `…_dsc_vid_144hz_v1` | `mipi_mot_vid_tianma_1080p_dsc_655_144hz` | `tianma` | `…-dsc-video-144hz-common-v1.dtsi` |
| `mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz_v2` | `…_dsc_vid_144hz_v2` | `mipi_mot_vid_tianma_1080p_dsc_655_144hz` | `tianma` | `…-dsc-video-144hz-common-v2.dtsi` |

The parts are therefore:

- **Tianma NT37703** — Tianma module, Novatek DDIC. Every init sequence opens
  with `2F`/`F0 55 AA 52 08 xx` page-switch writes and `FF AA 55 A5 8x` unlock
  writes, which is the Novatek register map; the panel also carries
  `qcom,mdss-dsc-novateck-ic`.
- **CSOT VTDR6115** — `qcom,mdss-dsi-panel-supplier = "csot"` while the part
  number uses Visionox's `VTDR` naming, the same family as the upstream
  `visionox,vtdr6130`. Whether the module is CSOT-built on a Visionox DDIC or
  the supplier string is a Moto labelling convention is **unconfirmed**; treat
  the part as "VTDR6115, Visionox DDIC register map" for driver purposes, which
  its init sequence (`F0 AA 10`/`FF 5A 8x` style) supports.

The `655` in the file names is a Moto panel-program code, not a resolution or a
refresh rate: the same display generation is called `667` on other products
(`parrot-sde-display-*` include `dsi-panel-mot-csot-vtdr6115-667-1080x2400-*`
and `dsi-panel-mot-tianma-nt37703-*` variants that bronco does **not** use).
What it encodes is **unconfirmed**.

### 1.2 Which SKU ships which variant — not answerable from this tree

There is exactly one display overlay per bronco build stage (`evb1`), and it
contains both families. `cape-sde-display-bronco-common-base.dtsi` also leaves
the boot panel as the dummy:

```
&sde_dsi { qcom,dsi-default-panel = <&mot_dummy_vid_qhd>; };
```

`dsi-panel-mot-dummy-qhd-video.dtsi` is a 540x960, 24 bpp, non-DSC video panel
whose only purpose is to let the vendor display stack come up before the real
panel is identified; it is not a bronco part.

The only DT-side statement about which panel is present is the touch controller,
which lists all six nodes:

```
&qupv3_se4_spi {
	goodix-berlin@0 {
		panel = <&mot_csot_vtdr6115_655_1080x2400_dsc_vid
			&mot_csot_vtdr6115_655_1080x2400_dsc_vid_144hz
			&mot_csot_vtdr6115_655_1080x2400_dsc_vid_144hz_v1
			&mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz
			&mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz_v1
			&mot_tianma_nt37703_655_1080x2400_dsc_vid_144hz_v2>;
	};
};
```

Conclusion: panel selection is a **runtime** decision made by Moto's vendor
display driver from a panel/DDIC ID read over DSI (the panel nodes carry ESD and
cell-ID read commands for exactly this purpose — see §2.7). The mapping
"build stage (EVT/DVT/PVT) → panel variant" is **unconfirmed** and is not
encoded anywhere in `kernel-devicetrees/`.

What the driver actually needs from this is narrower: the two part families
differ in DSC slice geometry, init sequences, and one DSC quirk (§2.2, §3). The
`v0`/`v1`/`v2` variants differ only inside their own family, mostly in the init
sequence and the DFPS encodings. A single driver per family, with the variants
selected at probe time, is the natural shape — but see §5.1 for why the variant
question is the first thing to settle.

## 2. Facts the driver needs

Both panels, all variants, unless stated otherwise.

| Property | Tianma NT37703 | CSOT VTDR6115 | Where |
|---|---|---|---|
| Mode | video | video | `qcom,mdss-dsi-panel-type` |
| Resolution | 1080 x 2400 | 1080 x 2400 | `-panel-width` / `-panel-height` |
| Physical size | 68 x 152 mm | 68 x 152 mm | `qcom,mdss-pan-physical-*-dimension` |
| Uncompressed bpp | 30 (10 bpc) | 30 (10 bpc) | `qcom,mdss-dsi-bpp` |
| Lanes | 4 | 4 | `qcom,mdss-dsi-lane-{0,1,2,3}-state` |
| Refresh modes | 144/120/90/60 | 144/120/90/60 | `qcom,dsi-supported-dfps-list` |
| DSC slices across | 2 x 540 px | 2 x 540 px | `qcom,mdss-dsc-slice-width` |
| DSC slice height | 20 | 12 | `qcom,mdss-dsc-slice-height` |
| DSC slices per line (`slice_count`) | 2 | 2 | derived: 1080 / 540 |
| DSC slices per frame | 2 x 120 = 240 | 2 x 200 = 400 | derived: 2400 / slice-height |
| DSC slices per packet | 2 (both slices in one packet) | 2 | `qcom,mdss-dsc-slice-per-pkt` |
| DSC bits/component | 10 | 10 | `qcom,mdss-dsc-bit-per-component` |
| DSC bits/pixel | 8 | 8 | `qcom,mdss-dsc-bit-per-pixel` |
| Block prediction | on | on | `qcom,mdss-dsc-block-prediction-enable` |
| Extra DSC quirk | `qcom,mdss-dsc-novateck-ic` | none | Tianma only |
| Reset GPIO | TLMM GPIO 0 | TLMM GPIO 0 | `qcom,platform-reset-gpio = <&tlmm 0 0>` |
| Reset timing | 1 ms high, 1 ms low, 10 ms high | 2 ms high, 5 ms low, 20 ms high | `qcom,mdss-dsi-reset-sequence` |
| TE | not needed (video mode); wired as GPIO 86 anyway | same | `qcom,platform-te-gpio = <&tlmm 86 0>` |
| Backlight | DCS 0x51, 2-byte, 0..4095, exponential | same | `qcom,mdss-dsi-bl-*`, `qcom,bklt-dcs-2bytes-enabled`, `qcom,mdss-dsi-bl-is-exponent` |

### 2.1 Regulator rails

Named as the downstream supply entries, with the PMIC resource each one is
(`kernel-devicetrees/qcom/cape-regulators.dtsi`); the bronco display DTS binds
them in `&sde_dsi` and their allowed voltages in two supply sets.

| Downstream name | Rail | Voltage (Tianma set `dsi_panel_pwr_supply_tm`) | Voltage (CSOT set `dsi_panel_pwr_supply`) | Post-on / pre-off sleep |
|---|---|---|---|---|
| `vddio` | PM8350C LDO12 (`L12C`) | 1.800 V | 1.800 V | 1 ms / 0 ms |
| `ddic` | PM8350B LDO1 (`L1D`) | 1.250 V | 1.296 V | 3 ms / 2 ms |
| `vci` | PM8350C LDO13 (`L13C`) | 3.000 V | 3.000 V | 10 ms (Tianma) / 1 ms (CSOT), 0 ms pre-off |

`&L1D` is raised in `cape-sde-display-bronco-common-base.dtsi` to
`regulator-min-microvolt = <1250000>` / `max = <1296000>` / `init = <1250000>`,
i.e. the rail is shared and the CSOT variant needs the top of that range.

DSI controller and PHY rails are separate and already wired downstream in
`cape-sde.dtsi`: `&mdss_dsi0` `vdda-1p2-supply = <&L10C>` (PM8350C LDO10, 1.2 V)
and `&mdss_dsi_phy0` `vdda-0p9-supply = <&L5B>` (PM8350 LDO5, 0.88 V).

Upstream naming, for the board file: `vreg_l5b_0p88` and `vreg_l10c_1p2`
already exist in `mainline/dts/sm8475-motorola-bronco.dts`. `L12C`, `L13C` and
`L1D` do **not** exist yet — the board defines `ldo2`/`ldo10`/`ldo11` of
PM8350C and `ldo2`/`ldo5`/`ldo7`/`ldo9` of PM8350B, so `ldo12`, `ldo13`
(PM8350C) and `ldo1` (PM8350B) have to be added for the panel.

### 2.2 DSC geometry against the upstream DPU

This is the detail that decides whether the stock upstream DPU can drive these
panels at all, so it is worth stating precisely.

- `drivers/gpu/drm/msm/disp/dpu1/catalog/dpu_8_1_sm8450.h` declares four DSC
  encoders (`dsc_count = 4`).
- `dpu_encoder_update_topology()` (`dpu_encoder.c`, around line 672) sets
  `topology->num_dsc = 2` whenever the panel reports DSC and the catalog has
  >= 2 DSC blocks, then programs `DSC_MODE_SPLIT_PANEL` and two ping-pongs for
  one interface.
- Consequence: the driver must report `slice_width = 540`,
  `slice_count = 2`, `pic_width = 1080` — one DSC block per half of the line.
  Both bronco panels match this exactly (`slice-width = <540>`,
  `slice-per-pkt = <2>` on a 1080-wide panel).
- `dpu_encoder.c` supports DSC in video mode (`DSC_MODE_VIDEO`), so video mode
  is not a problem for the upstream DPU. `dsi_host.c` fills in the DSC rate
  control parameters itself (`dsi_populate_dsc_params()`), so the panel driver
  does **not** need to compute them.
- `dsi_host.c` treats any DSC panel as widebus
  (`msm_dsi_host_is_wide_bus_enabled()` returns true whenever `dsi->dsc` is
  set). Whether that assumption holds for a 4-lane 1080p panel is a bring-up
  risk, not a documented fact — see §5.4.

### 2.3 Bit clock

Not stated. The per-panel `timing@0` node has
`//qcom,mdss-dsi-panel-clockrate = <400000000>;` **commented out** in every one
of the six nodes, so the vendor driver computes the clock from the timing and
DSC parameters. `qcom,mdss-dsi-panel-phy-timings` is present in the base DTS
(`[00 1D 07 07 17 22 07 07 08 02 04 00 19 0C]` for Tianma,
`[00 1C 07 07 17 21 07 07 08 02 04 00 18 0C]` for CSOT) but those are PHY
settle/eot *codes*, not clock rates, and upstream's `dsi_phy_7nm.c` derives its
own timings from the mode, so they are not portable to mainline.

Derived line rates, purely arithmetic from resolution + porches + DSC (8 bpp
over 4 lanes), for orientation:

| Timing | htotal x vtotal @ fps | mode pixel clock | compressed link rate / lane |
|---|---|---|---|
| CSOT 144 Hz (`vfp` 33) | 1176 x 2445 @ 144 | 414.0 MHz | ~828 Mbit/s |
| CSOT `-common` "60 Hz" node (`vfp` 2484) | 1176 x 4896 @ 60 | 345.4 MHz | ~691 Mbit/s |
| CSOT `-v1` 144 Hz (`vfp` 28) | 1176 x 2440 @ 144 | 413.2 MHz | ~826 Mbit/s |
| Tianma 144 Hz | 1116 x 2460 @ 144 | 395.3 MHz | ~791 Mbit/s |

The commented-out `400000000` is the same order as the Tianma mode clock
(395 MHz) and the CSOT one (414 MHz); it is plausibly that value rounded, but
what the vendor property means exactly is **unconfirmed**.

### 2.4 Timing parameters

| | hfp | hbp | hpw | hsync-skew | vbp | vfp | vpw | total |
|---|---|---|---|---|---|---|---|---|
| Tianma (all variants) | 16 | 16 | 4 | 0 | 14 | 44 | 2 | 1116 x 2460 |
| CSOT `-common` | 32 | 32 | 32 | 0 | 8 | 2484 | 4 | 1176 x 4896 |
| CSOT `-144hz-common` | 32 | 32 | 32 | 0 | 8 | 33 | 4 | 1176 x 2445 |
| CSOT `-144hz-common-v1` | 32 | 32 | 32 | 0 | 8 | 28 | 4 | 1176 x 2440 |

The CSOT `-common` node's 2484-line vertical front porch is not a typo: it is a
second DT node declaring the same 1080x2400 panel at 60 Hz with a much taller
VFP (4896 total lines) and a correspondingly lower mode clock (345 MHz against
414 MHz). `panel-name` is identical in all three CSOT nodes and none of them
names a different part, so these are three modes of one panel, not three
panels. Which one the vendor driver actually uses at boot — and therefore which
timing the panel is in when mainline takes over — is **unconfirmed**.

On mainline this becomes one `drm_display_mode` at 144 Hz plus the DSI command
sequences for the refresh switch (§3.5); there is no reason to carry three
panel nodes.

A related oddity worth knowing before M2: the splash framebuffer in
`mainline/dts/sm8475-motorola-bronco.dts` is declared 1080 x **2412**, 12 lines
taller than the panel. What ABL programs there is **unconfirmed**; it is a
reminder that the bootloader's mode and ours need not agree.

### 2.5 Reset, TE and pinctrl

- **Reset = TLMM GPIO 0**, shared by both parts, `sde_dsi_active` /
  `sde_dsi_suspend` mux `gpio0` as plain GPIO with 8 mA drive / 2 mA
  drive+pull-down (`cape-sde-display-pinctrl.dtsi`).
- Polarity: `qcom,mdss-dsi-reset-sequence` values of 1 mean "released", 0 means
  "asserted"; the sequence releases, pulses low, and releases again. Upstream
  that is `reset-gpios = <&tlmm 0 GPIO_ACTIVE_LOW>` with the GPIO requested
  `GPIOD_OUT_LOW` and toggled exactly as `visionox_vtdr6130_reset()` does.
  Whether GPIO 0 is physically active-low is **unconfirmed** (the vendor DTS
  carries no polarity).
- GPIO 0 is also the `qupv3_se0_i2c` SDA pin in `cape-pinctrl.dtsi`. bronco
  never enables `qupv3_se0` (the board uses `i2c5` and `spi4`), so there is no
  conflict — but keep `qupv3_se0` disabled, because its pinmux claims the same
  pad.
- **TE (GPIO 86) is not needed**: both panels are video mode. The vendor DTS
  wires it (`sde_te_active`, `qcom,platform-te-gpio`) because the vendor stack
  serves command-mode panels from the same code path. Upstream takes TE from
  `qcom,te-source` on the *DSI endpoint* (`dsi_host_parse_dt()`,
  `msm_dsi_get_te_source()`) and only the command-mode path consumes it, so do
  not add it to the panel node.
- `qcom,mdss-dsi-lp11-init` is set on both parts, i.e. the panel expects LP-11
  before the init sequence: upstream that is `MIPI_DSI_MODE_LPM` on the init
  writes.
- `qcom,mdss-dsi-bllp-eof-power-mode` and `-bllp-power-mode` are set on both
  parts; there is **no** `qcom,mdss-dsi-tx-eot-append`. My reading is that
  absence means "no EOT append", i.e. upstream
  `MIPI_DSI_MODE_NO_EOT_PACKET` should be set. That inversion is
  **unconfirmed** and is cheap to A/B test (§5.5).

### 2.6 Backlight

No backlight IC, no PWM, no WLED node anywhere in the bronco display DTS:
`qcom,mdss-dsi-bl-pmic-control-type = "bl_ctrl_dcs"` on both parts, i.e.
brightness is the DDIC's own DCS brightness register.

| | Tianma | CSOT |
|---|---|---|
| Control type | `bl_ctrl_dcs` | `bl_ctrl_dcs` |
| Width | 2 bytes (`qcom,bklt-dcs-2bytes-enabled`) | 2 bytes |
| Range | 1..4095 | 1..4095 |
| Mapping | `qcom,mdss-dsi-bl-is-exponent` | `qcom,mdss-dsi-bl-is-exponent` |
| Init value written | `51 00 00` in init | `51 00 00` in init |
| HBM | `A9 01 00 51 …` + `51 0F FF` | `51 0F FF`, `62`, `C6`, `63 03 FF` |
| FOD HBM | `A9 01 00 51 09 0A 8F FF …` | `F0 AA 13` / `C6 01` / `63 03 FF` / `51 06 8F` / `62 03` |
| Local HBM | commands + LHBM gating (`panel-lhbm-*`) | commands + `alpha-table` (4096 entries) |

Upstream equivalent of `bl_ctrl_dcs` is a panel-owned software backlight:
`mipi_dsi_dcs_set_display_brightness_large()` with `max_brightness = 4095`,
exactly as `panel-visionox-vtdr6130.c` and `panel-novatek-nt37700f.c` do. The
`-is-exponent` flag means the vendor driver applies a perceptual curve to the
userspace value; upstream's `backlight_get_brightness()` is linear, so a
straight pass-through gives a usable but wrongly-shaped brightness ramp
(too bright at the low end). No curve table is present in the DTS for either
part — only CSOT's local-HBM alpha table exists, which is a different thing.
**Unconfirmed**: whether Android/mainline userspace is expected to compensate.

### 2.7 ESD / panel status / cell ID (not needed for first light, kept for later)

- Tianma: status read `06 01 00 01 00 00 01 0A` in LP mode, expect `0x9C`;
  cell ID: `39 01 00 00 00 00 03 F0 AA 10` then read 23 bytes of `AC`.
- CSOT: status read `06 01 00 01 00 00 01 66` in LP mode, expect 3 bytes of 0.
- Both: `qcom,esd-check-enabled`, `qcom,mdss-dsi-no-panel-on-read-support`.

## 3. Init sequences

Format of a downstream command line is
`dtype last vc ack wait len_hi len_lo payload…`. `39` is a DCS long write,
`05` is a DCS short write with no parameter, `wait` is a delay in milliseconds
applied after the command is sent, `last = 01` marks the end of the sequence.
The tables below give `wait` and the payload only. Every command in every one
of these init sequences carries `wait = 0` except the exit-sleep write, which
carries 120 ms. All of them run in LP mode
(`qcom,mdss-dsi-on-command-state = "dsi_lp_mode"`).

Command counts, counted from the files: Tianma `v0`/`v1`/`v2` = 43 / 42 / 40;
CSOT `-common` / `-144hz-common` / `-144hz-common-v1` = 20 / 28 / 23.

### 3.1 Tianma NT37703, `v0` — full sequence

`dsi-panel-mot-tianma-nt37703-655-1080x2400-dsc-video-144hz-common.dtsi`,
`qcom,mdss-dsi-on-command`, 43 commands. Structure: page 0 setup, column/page
address window, tear-on and brightness, Novatek unlock + timing tweaks, one
40-byte `A9` gamma/EM table, a second round of page-switched register writes,
then sleep-out / display-on.

| # | wait | payload |
|---|---|---|
| 1 | 0 | `2F 00` |
| 2 | 0 | `88 01 02 1B 08 77` |
| 3 | 0 | `87 20` |
| 4 | 0 | `2A 00 00 04 37` |
| 5 | 0 | `2B 00 00 09 5F` |
| 6 | 0 | `90 03 03` |
| 7 | 0 | `53 20` |
| 8 | 0 | `3B 00 10 00 2C 00 10 00 2C 00 10 00 2C 00 10 00 2C` |
| 9 | 0 | `FF AA 55 A5 80` |
| 10 | 0 | `6F 15` |
| 11 | 0 | `F8 01 E1` |
| 12 | 0 | `FF AA 55 A5 80` |
| 13 | 0 | `6F 17` |
| 14 | 0 | `F4 02` |
| 15 | 0 | `FF AA 55 A5 81` |
| 16 | 0 | `6F 13` |
| 17 | 0 | `F9 01` |
| 18 | 0 | `FF AA 55 A5 81` |
| 19 | 0 | `6F 3C` |
| 20 | 0 | `F5 87` |
| 21 | 0 | `35 00` |
| 22 | 0 | `51 00 00` |
| 23 | 0 | `A9 01 00 2F 00 00 02 02 00 E4 02 03 05 99 02 00 C0 0E 0E 07 02 00 C0 03 03 31 02 00 C0 2E 2F 14 26 02 00 C0 30 31 01 42` |
| 24 | 0 | `F0 55 AA 52 08 01` |
| 25 | 0 | `6F 03` |
| 26 | 0 | `C7 47` |
| 27 | 0 | `F0 55 AA 52 08 00` |
| 28 | 0 | `6F 06` |
| 29 | 0 | `B5 29` |
| 30 | 0 | `6F 07` |
| 31 | 0 | `B5 2B 1B 00 32` |
| 32 | 0 | `F0 55 AA 52 08 00` |
| 33 | 0 | `6F 0C` |
| 34 | 0 | `C3 04` |
| 35 | 0 | `C5 00 00 00` |
| 36 | 0 | `F0 55 AA 52 08 05` |
| 37 | 0 | `6F 03` |
| 38 | 0 | `EC 00` |
| 39 | 0 | `6F 06` |
| 40 | 0 | `EC C8` |
| 41 | 0 | `8B 00 00` |
| 42 | 120 | `11` (exit sleep) |
| 43 | 0 | `29` (display on) |

Off sequence (state `dsi_lp_mode`): `05 01 00 00 00 00 01 28` (display off) then
`05 01 00 00 78 00 01 10` (sleep in, 120 ms).

### 3.2 Tianma NT37703, `v1` and `v2` — deltas

Both are the same skeleton as §3.1 with a different command order and a few
values changed, in 42 (`v1`) and 40 (`v2`) commands. Everything not listed in
the table below is the same command with the same payload, in the same relative
order.

| | `v1` | `v2` |
|---|---|---|
| Inserted directly after the leading `2F 00` | `F0 55 AA 52 08 00`, `6F 06`, `B5 29`, `6F 07`, `B5 2B 1B 00 32` | same block, but it moves above `2F 00`, so `v2` starts with `F0 55 AA 52 08 00` |
| Where `2F 00` ends up | still first | after `51 00 00`, just before the `F0 55 AA 52 08 01` block |
| `F5` value (page `FF AA 55 A5 81` / `6F 3C`) | `F5 81` (`v0` has `F5 87`) | `F5 81` |
| `3B` timing write (17 bytes) | present | **absent** |
| 40-byte `A9` table | **absent** | **absent** |
| `C3 04` + `C5 00 00 00` (page 0) | present | **absent** |
| Page 05 `EC 00` / `EC C8` block | present | **absent** |
| `F0 55 AA 52 08 01` / `6F 03` / `C7 47` | moved after the `C5`/`EC` blocks, last before `8B 00 00` | moved earlier, directly after `2F 00` |
| New page-0 and page-3 writes | — | `6F C4`, `B2 09 84 09 84 09 84 16 D6`, `F0 55 AA 52 08 03`, `6F 33`, `C6 00 18 00 18 00 18 00 18`, `6F 01`, `2F 83` |

`v2`'s `B2`/`C6` writes and the trailing `2F 83` have no counterpart in `v0`;
what they configure is **unconfirmed** (they look like a DDIC revision
workaround).

### 3.3 CSOT VTDR6115, 144 Hz — full sequence

`dsi-panel-mot-csot-vtdr6115-655-1080x2400-dsc-video-144hz-common.dtsi`,
`qcom,mdss-dsi-on-command`, 28 commands. Structure: DCS setup, panel
configuration page (`F0 AA 10`, `B1` timing, `B9`), power/EM block
(`F0 AA 13`), unlock pages (`FF 5A 8x`) for two vendor registers, DSC setup
block `D0`, then sleep-out / display-on.

| # | wait | payload |
|---|---|---|
| 1 | 0 | `03 01` |
| 2 | 0 | `53 20` |
| 3 | 0 | `51 00 00` |
| 4 | 0 | `6F 01` |
| 5 | 0 | `35 00` |
| 6 | 0 | `55 10` |
| 7 | 0 | `59 09` |
| 8 | 0 | `6C 02` |
| 9 | 0 | `F0 AA 10` |
| 10 | 0 | `B1 01 57 00 0C 0D 80 00 01 57 00 0C 02 10 00 01 57 00 0C 00 24 00` |
| 11 | 0 | `B9 01 1C` |
| 12 | 0 | `F0 AA 13` |
| 13 | 0 | `E3 09 90` |
| 14 | 0 | `FF 5A 80` |
| 15 | 0 | `65 0E` |
| 16 | 0 | `F9 B9` |
| 17 | 0 | `FF 5A 81` |
| 18 | 0 | `65 03` |
| 19 | 0 | `F4 03` |
| 20 | 0 | `65 08` |
| 21 | 0 | `F6 51 44` |
| 22 | 0 | `FF 5A 00` |
| 23 | 0 | `F0 AA 00` |
| 24 | 0 | `F0 AA 10` |
| 25 | 0 | `D0 84 15 50 14 20 00 29 2C 11 32 00 00 48 22 50 00 00 00 05 05 11 11` |
| 26 | 0 | `5E 00` |
| 27 | 120 | `11` (exit sleep) |
| 28 | 0 | `29` (display on) |

Off sequence (state `dsi_lp_mode`): `05 01 00 00 11 00 01 28` (17 ms), then
`05 01 00 00 78 00 01 10` (120 ms).

### 3.4 CSOT VTDR6115, `-common` (60 Hz mode) and `v1` — deltas

Same skeleton, different values, in 20 (`-common`), 28 (`-144hz-common`) and
23 (`v1`) commands, with a couple of blocks dropped or reordered.

| | `-common` (60 Hz node) | `v1` |
|---|---|---|
| `6C` value (step 8) | `6C 00` | `6C 02` |
| `B1` timing write (step 10) | **absent** | **absent** |
| `B9` write | present as `B9 01 24`, after a second `F0 AA 10` near the end | **absent** (the 144 Hz node has `B9 01 1C` here) |
| `F0 AA 13` / `E3 09 90` | **absent** | **absent** |
| `FF 5A 80` / `65 0E` / `F9 B9` group | **absent** | present |
| `65 08` / `F6 51 44` pair | **absent** | present |
| Position of the `D0` DSC block | early, right after the first `F0 AA 10` | last, after `F0 AA 10` that follows `F0 AA 00` |
| Commented-out lines left in the file | `F0 AA 12` + `C7 00 00` | `dfps-48` group |

So `-common` is the shortest of the three (20 commands) and `v1` is
`-144hz-common` minus the timing writes and the power/EM block.

### 3.5 Refresh-rate switch sequences

These are the commands that distinguish the variants most visibly, and they are
the ones a mainline driver would carry for `drm_connector` mode switching.

Tianma:

| Target | `v0` | `v1` | `v2` |
|---|---|---|---|
| 144 Hz | `2F 00` | `2F 00` | `2F 00` |
| 120 Hz | `2F 01` | `2F 01` | `2F 01` |
| 90 Hz | `A9 01 00 2F 00 00 02 02 00 E4 02 03 02 65 02 00 C0 0E 0E 03 02 00 C0 03 03 21 02 00 C0 2E 2F 13 26 02 00 C0 30 31 01 32` | `2F 02` | `2F 02` |
| 60 Hz | `A9 01 00 2F 00 00 02 02 00 E4 02 03 05 99 02 00 C0 0E 0E 07 02 00 C0 03 03 31 02 00 C0 2E 2F 14 26 02 00 C0 30 31 01 42` | `2F 03` | `2F 03` |
| 48 Hz | commented out (`6C`,`62`,`F0 AA 10`,`B1`,`F0 AA 13`,`C8`,`CB`,`F0 AA 1B`,`C0`) | — | — |

CSOT (`-common`), all with `wait = 0x40` on every command except the last one,
which has `wait = 0`; `(x9)` marks the nine `00 28` padding words inside the
`CB` payload:

| Target | Payload chain |
|---|---|
| 48 Hz | `6C 00`, `62 00`, `F0 AA 10`, `B1 01 98 00 0C 0E 7C`, `F0 AA 13`, `C8 10 90 10 42 13 0E 00 29`, `CB 17 E8 16 78 15 B0 14 48 11 98 0C 18 01 E4 00 28 (x9)`, `F0 AA 1B`, `C0 00 07 0B 03 09 05 0D 01 08 0C 04 0A 06 0E 02` |
| 60 Hz | `6C 00`, `62 00`, `F0 AA 10`, `B1 01 98 00 0C 09 B4`, `F0 AA 13`, `C8 10 90 10 42 13 0B 00 21`, `CB 13 20 11 F0 11 50 10 2C 0E 0C 09 A8 01 84 00 20 (x9)`, `F0 AA 1B`, `C0 00 04 08 02 06 0A 01 05 09 03 07 0B 00 00 00` |
| 90 Hz | `6C 01`, `62 01`, `F0 AA 10`, `B1 01 98 00 0C 09 B4 00 01 98 00 0C 03 54 00 01 57 00 0C 00 1C 00` |
| 120 Hz | `6C 01`, `62 00`, `F0 AA 10`, `B1 01 98 00 0C 09 B4 00 01 98 00 0C 00 24 00 01 57 00 0C 00 1C 00` |
| 144 Hz | `6C 02`, `62 00` |

In the 144 Hz node its own 48 Hz sequence is commented out and every live
sequence ends with `F0 AA 10` plus a trailing `BA 00`. In `v1` the 48 Hz chain
is live (same payloads as `-common` above), 60 Hz and 144 Hz are the bare
`6C`/`62` pair, 90 Hz and 120 Hz write `B1` with slightly different values
(`0D 74`/`05 D4` and `0D 74`/`02 04`), and there is no `BA` write anywhere.

### 3.6 The one truly large blob

`dsi-panel-mot-csot-vtdr6115-655-1080x2400-dsc-video-{common,144hz-common,144hz-common-v1}.dtsi`
each carry `qcom,mdss-dsi-panel-local-hbm-alpha-table`: 4096 decimal entries
(`0 172 173 … 1023 1023`) over 256 lines — lines 88-344 in the `-common` file,
89-345 and 90-346 in the other two, byte-identical in all three (checked).
It is a brightness to HBM-alpha lookup used only by local-HBM (peak brightness)
mode, not by the DSC or init path. Do not transcribe it into a panel driver; if
local HBM is ever implemented, parse it from DT or generate it.

## 4. Driver skeleton plan

### 4.1 Shape

Two new upstream-style panel drivers, one per part family, following
`panel-visionox-vtdr6130.c` (closest analogue: same DDIC family, same
1080x2400 DSC video-mode geometry) rather than
`panel-motorola-mot.c`:

| | Tianma | CSOT |
|---|---|---|
| File | `drivers/gpu/drm/panel/panel-novatek-nt37703.c` | `drivers/gpu/drm/panel/panel-visionox-vtdr6115.c` |
| Compatible | `novatek,nt37703` | `visionox,vtdr6115` |
| Model reference | `panel-visionox-rm692e5.c` for the DSC config (see below), `panel-novatek-nt37801.c` for register style | `panel-visionox-vtdr6130.c` |
| Kconfig | `CONFIG_DRM_PANEL_NOVATEK_NT37703` | `CONFIG_DRM_PANEL_VISIONOX_VTDR6115` |

`panel-visionox-rm692e5.c` is the most useful file in the tree for this job even
though it is a different part: 1080x2400, 68x152 mm, 4 lanes, and
`slice_width = 540`, `slice_height = 20`, `slice_count = 1080 / slice_width`,
`bits_per_component = 10`, `bits_per_pixel = 8 << 4`, `block_pred_enable` —
byte for byte the DSC configuration bronco's Tianma part needs. It is
command mode where bronco is video mode; that is the only structural
difference.

`motorola,mot-panel` is not a shortcut: it drives a 540x960, 2-lane panel from a
single hardcoded init sequence, hardcodes the mode, and has no DSC support. The
resemblance is boilerplate only.

If one file is preferred over two, a single `panel-motorola-bronco.c` with both
compatibles and a per-part ops table is defensible; upstream review usually
prefers one file per DDIC.

### 4.2 API to use (what this tree actually has)

Verified present in `linux-mainline/`:

| Helper | Header | Use |
|---|---|---|
| `devm_drm_panel_alloc()`, `devm_drm_panel_add()`, `devm_mipi_dsi_attach()` | `drm/drm_panel.h`, `drm/drm_mipi_dsi.h` | devm-style probe, as in `panel-motorola-mot.c` |
| `struct mipi_dsi_multi_context`, `mipi_dsi_dcs_write_seq_multi()` | `drm/drm_mipi_dsi.h` | one call per init command; `ctx.accum_err` carries failures |
| `mipi_dsi_generic_write_seq_multi()` | same | for writes that must not be DCS-typed |
| `mipi_dsi_dcs_exit_sleep_mode_multi()`, `mipi_dsi_dcs_set_display_on_multi()`, `mipi_dsi_dcs_set_display_off_multi()`, `mipi_dsi_dcs_enter_sleep_mode_multi()`, `mipi_dsi_msleep()` | same | the `11`/`29`/`28`/`10` tail with delays |
| `mipi_dsi_dcs_set_display_brightness_large()` | same | 2-byte DCS brightness, 0..4095 |
| `mipi_dsi_picture_parameter_set_multi()` | same | sends the DSC PPS |
| `drm_dsc_pps_payload_pack()` | `drm/display/drm_dsc_helper.h` | packs `drm_dsc_config` into a PPS |
| `mipi_dsi_compression_mode_multi()` | `drm/drm_mipi_dsi.h` | used by `panel-novatek-nt37801.c`; optional |
| `drm_connector_helper_get_modes_fixed()` | `drm/drm_probe_helper.h` | single fixed mode |
| `devm_regulator_bulk_get_const()` | `linux/regulator/consumer.h` | supplies |
| `devm_gpiod_get(dev, "reset", GPIOD_OUT_LOW)` | `linux/gpio/consumer.h` | reset |
| `devm_backlight_device_register()` | `linux/backlight.h` | DCS backlight |
| `drm_panel_of_backlight()` | `drm/drm_panel.h` | only if a real backlight node ever appears; not applicable today |

DSC configuration to set in probe, per part:

```
/* both */
dsc.dsc_version_major   = 1;      /* DSC 1.1; 1/1 is the Novatek precedent   */
dsc.dsc_version_minor   = 1;
dsc.slice_width         = 540;
dsc.slice_count         = 2;      /* 1080 / 540                             */
dsc.bits_per_pixel      = 8 << 4; /* 8 bpp, fractional nibble must be zero  */
dsc.block_pred_enable   = true;

/* Tianma */
dsc.slice_height        = 20;
dsc.bits_per_component  = 10;     /* downstream mdss-dsc-bit-per-component  */

/* CSOT */
dsc.slice_height        = 12;
dsc.bits_per_component  = 10;

dsi->dsc        = &ctx->dsc;
dsi->lanes      = 4;
dsi->format     = MIPI_DSI_FMT_RGB888;
dsi->mode_flags = MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_LPM;
```

Notes on those:

- `bits_per_component = 10` is the difference from both video-mode DSC
  references in this tree (`panel-visionox-vtdr6130.c` and
  `panel-novatek-nt37801.c` use 8); the two panels that do use 10
  (`panel-novatek-nt36536.c`, `panel-visionox-rm692e5.c`) are command mode.
  `dsi_populate_dsc_params()` accepts 8/10/12, so 10 is legal on this DSI
  host.
- `slice_count = 2` is what makes the DPU pick its 2-DSC split-panel path
  (§2.2). `slice_height` follows the downstream values; the DPU computes
  `initial_lines` from `slice_width` and `bits_per_component`, so the height
  mainly has to be self-consistent with `slice_count`.
- `MIPI_DSI_MODE_DSC_ALL_SLICES_IN_PKT` (BIT(13) in
  `include/drm/drm_mipi_dsi.h`) is the upstream flag that means what
  `qcom,mdss-dsc-slice-per-pkt = <2>` means. Set it, or all slices land in
  separate packets.
- `bits_per_component = 10` also sets the DPU's per-pclock byte count
  (`dsc->bits_per_component * 3` in `dsi_host.c`), so it is not cosmetic.
- Solution for `qcom,mdss-dsc-novateck-ic` (Tianma): start from DSC 1.1
  (`major = 1`, `minor = 1`, the `panel-novatek-nt37801.c` values). If the panel
  shows garbage on the first frame with a correct PPS, try `minor = 2`. The
  vendor property's exact effect is **unconfirmed**.
- `dsi->mode_flags` for video mode: the downstream
  `qcom,mdss-dsi-traffic-mode = "non_burst_sync_event"` maps to
  `MIPI_DSI_MODE_VIDEO` without `MIPI_DSI_MODE_VIDEO_SYNC_PULSE`; the missing
  `qcom,mdss-dsi-tx-eot-append` most likely means
  `MIPI_DSI_MODE_NO_EOT_PACKET` (§2.5, §5.5). Do not copy
  `MIPI_DSI_MODE_VIDEO_HSE` or `MIPI_DSI_MODE_VIDEO_BURST` from the other
  drivers: `non_burst_sync_event` is neither.
- `ctx->panel.prepare_prev_first = true` — needed, as in both reference drivers.

### 4.3 DT properties the driver consumes

Panel node (`dsi0` child):

```dts
panel@0 {
	compatible = "novatek,nt37703";        /* or "visionox,vtdr6115" */

	reg = <0>;

	vddio-supply = <&vreg_l12c_1p8>;       /* to be added to PM8350C */
	vdd-supply   = <&vreg_l1d_1p25>;       /* "ddic" downstream; add to PM8350B */
	vci-supply   = <&vreg_l13c_3p0>;       /* to be added to PM8350C */

	reset-gpios = <&tlmm 0 GPIO_ACTIVE_LOW>;

	pinctrl-names = "default";
	pinctrl-0 = <&panel_reset_default>;

	port {
		panel_in: endpoint {
			remote-endpoint = <&mdss_dsi0_out>;
		};
	};
};
```

Board-side wiring, all of which is currently absent from
`mainline/dts/sm8475-motorola-bronco.dts`:

1. `&mdss { status = "okay"; }`, `&mdss_dsi0 { status = "okay"; }`,
   `&mdss_dsi0_phy { vdds-supply = <&vreg_l5b_0p88>; status = "okay"; }`
   (`vdds-supply` is the name `dsi_phy_7nm.c` expects; `vreg_l5b_0p88` already
   exists in the board file).
2. The three panel rails: `ldo12` and `ldo13` in the `qcom,pm8350c-rpmh-regulators`
   block, `ldo1` in the `qcom,pm8350b-rpmh-regulators` block.
3. `panel_reset_default` pinmux for TLMM GPIO 0 (plain GPIO, 8 mA,
   `bias-disable`), copied from `sde_dsi_active`.
4. The `panel@0` node under `&mdss_dsi0`, plus `&mdss_dsi0_out` endpoint wiring
   (the `mdss_dsi0_out` label already exists with an empty endpoint in
   `sm8450.dtsi`).
5. Retire `simple-framebuffer` from `chosen` once the panel path works
   (G4's "simplefb retired" criterion), not before — it is the only console
   today.
6. `mainline/bronco.config`: `CONFIG_DRM_PANEL_NOVATEK_NT37703`,
   `CONFIG_DRM_PANEL_VISIONOX_VTDR6115`, and make sure
   `CONFIG_DRM_MSM`, `CONFIG_DRM_MSM_DSI`, `CONFIG_BACKLIGHT_CLASS_DEVICE` are
   set. The two new `drivers/gpu/drm/panel/Kconfig` entries should follow
   `DRM_PANEL_VISIONOX_VTDR6130`: `depends on OF`, `depends on DRM_MIPI_DSI`,
   `depends on BACKLIGHT_CLASS_DEVICE`, `select DRM_DISPLAY_DSC_HELPER`,
   `select DRM_DISPLAY_HELPER`. `DRM_DISPLAY_DSC_HELPER` is a bool that
   `DRM_DISPLAY_HELPER` gates, so neither needs to be set by hand in
   `bronco.config`.

Vendor properties with **no** upstream equivalent, to be dropped rather than
translated: `qcom,dsi-select-clocks`, `qcom,mdss-dsi-dma-trigger`,
`-mdp-trigger`, `-dma-schedule-line`, `qcom,mdss-dsi-no-panel-on-read-support`,
`qcom,mdss-dsi-panel-phy-timings`, `qcom,display-topology`,
`qcom,default-topology-index`, `qcom,bl-dsc-cmd-state`,
`qcom,mdss-dsi-panel-status-*`, `qcom,mdss-dsi-panel-cellid-*` (unless ESD is
implemented), `qcom,mdss-dsi-underflow-color`, `-border-color`,
`qcom,mdss-dsi-h-sync-skew`, `pll_codes_region`.

## 5. Five highest-risk unknowns

Ordered by (probability of blocking) x (cost to answer). Each has a test that
does not need the driver to be finished.

### 5.1 Which panel variant is in the phone we have

The tree lists six panel nodes and never says which is present (§1.2). A
driver built against the wrong `v0/v1/v2` sequence gives no picture, and the
failure looks identical to a dozen other bring-up faults.

Cheapest test: read the panel name out of the *running* stock firmware, without
touching display code — `adb shell dmesg | grep -i mipi_mot` is where the vendor
SDE driver prints the name of the panel it selected, and it will contain
`tianma` or `csot` plus the variant if the driver logs one. Possible
alternatives, each **unconfirmed** for this product: a Moto factory panel-ID
node under `/sys/devices/...` and a name under `/sys/class/drm/`. If none of
those work, the family can still be separated over DSI once we can talk to the
panel at all: tianma answers `0x9C` to the `0A` status read, csot answers three
zero bytes to `66` (§2.7).

### 5.2 ABL/DPU disagreement about the mode

G4 requires DPU + DSI + panel to take over from `simplefb`. The splash
framebuffer is declared 1080x2412 (§2.4) while the panel is 1080x2400, and no
kernel of ours has booted on the phone yet (see `docs/mainline/README.md` for
the M2 state). If ABL leaves the DSI controller programmed in a state mainline's
`mdss` probe does not expect, the first modeset is where it will show.

Cheapest test: before any panel work, at M2, boot with
`&mdss`/`&mdss_dsi0`/`&mdss_dsi0_phy` enabled but *no* panel node and no
`simple-framebuffer` removal, and check `dmesg` for `msm-dsi`/`dispcc`/GDSC
probe lines and for the SDE/DPU bind. That costs one build and answers "does the
display subsystem come up at all on this SoC under our DT".

### 5.3 DSC timing in *video* mode at 10 bpc

The DSC *configuration* bronco needs is already proven in tree:
`panel-visionox-rm692e5.c` uses 10 bpc, 540x20 slices, `slice_count = 2` on the
same 1080x2400 panel geometry, and `panel-chipone-icna35xx.c` uses 12- and
20-line slices. What no panel in this tree does is run that geometry as a
**video-mode** panel: rm692e5 is command mode, and the two video-mode DSC
panels (`panel-visionox-vtdr6130.c`, `panel-novatek-nt37801.c`) are 8 bpc with
40-line slices.

The video-mode path in `dsi_host.c` is the one that divides the line up by
`dsc->bits_per_component * 3` (`dsi_update_dsc_timing()` with
`is_cmd_mode = false`, `dsi_adjust_pclk_for_compression()`) and
`dpu_encoder_dsc_initial_line_calc()` computes `initial_lines` from the same
numbers. An error there gives a horizontal offset or a band of noise rather
than a black screen.

Cheapest test: none of it is observable without a panel, so make it observable
early. Boot with the panel node present and `drm.debug=0x04`, and check that
the computed `hdisplay`/`ha_end`/`initial_lines` match the hand calculation:
`new_hdisplay = ceil(1080 * 8 / (10 * 3)) = 288`, so `new_htotal` is 384 for the
CSOT timing (1176 total) and 324 for the Tianma one (1116 total), and
`initial_lines` comes from `slice_width = 540`. If the arithmetic is right and
the panel still shows banding, the fault is in the panel's init or PPS, not in
the DPU.

### 5.4 widebus assumed for any DSC panel

`msm_dsi_host_is_wide_bus_enabled()` returns true for *any* `dsi->dsc`. With a
4-lane panel that assumption drives `bits_per_pclk` and the compressed
`dsi_adjust_pclk_for_compression()` arithmetic (§2.2). If bronco's DDICs expect
narrow-bus compressed data, the symptom is horizontal scaling/tearing rather
than a black screen, and the vendor DTS gives no explicit
widebus flag to check against — `qcom,display-topology = <1 1 1>` is the only
hint and its middle field's exact meaning is **unconfirmed**.

Cheapest test: after first light, program the same mode with
`MIPI_DSI_FMT_RGB101010` vs `RGB888` and compare; `dsi_host.c` already warns
("RGB101010 with DSC but without widebus, may need extra changes") when the
combination is inconsistent. If the image is scaled by exactly
`bits_per_component * 3 / 24`, widebus is the culprit — and the fix belongs in
`dsi_host.c`'s widebus decision, not in the panel driver.

### 5.5 Video-mode DSI flags: `non_burst_sync_event`, no EOT, LP11 init

Three separate flag decisions are inferred, not documented (§2.5): no
`MIPI_DSI_MODE_VIDEO_SYNC_PULSE`, `MIPI_DSI_MODE_NO_EOT_PACKET` set from the
*absence* of `qcom,mdss-dsi-tx-eot-append`, and `MIPI_DSI_MODE_LPM` during init
from `qcom,mdss-dsi-lp11-init`. All three are wrong in a way that produces a
blank or noisy panel with a perfect init sequence.

Cheapest test: they are three independent booleans, so A/B them one at a time
with a module parameter (or three builds) and watch for the first frame. Do
this *after* the panel's init sequence and PPS are proven to execute — verify
with `mipi_dsi` debug logging that all 43 (Tianma) or 28 (CSOT 144 Hz) commands
were accepted, which also catches a panel that NAKs an unsupported register.
EOT first: it is the one that most often shows as "backlight on, black
content".

### Also worth knowing (not in the five, but on the critical path)

Seven panel drivers in this tree set `slice_count = 2` explicitly
(`panel-chipone-icna35xx.c`, `panel-ilitek-ili9882t.c`, `panel-lg-sw43408.c`,
`panel-novatek-nt36536.c`, `panel-visionox-r66451.c`,
`panel-visionox-rm692e5.c`, `panel-visionox-vtdr6130.c`) and two more compute
it to 2 from the panel width (`panel-novatek-nt37801.c`,
`panel-samsung-s6e3ha8.c`). The DPU's
`DSC_MODE_SPLIT_PANEL` path from a DSI-attached panel is therefore exercised
code, not new ground — `panel-visionox-rm692e5.c` even matches bronco's slice
geometry (§4.1). That is the same topology the vendor stack calls
`qcom,display-topology = <1 1 1>`, so upstream and vendor agree on the
architecture. The risk is in the mode flags, the init sequences and the variant
question, not in whether the hardware can be driven this way.
