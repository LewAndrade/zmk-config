# ZMK config for Sofle

Personal [ZMK Firmware](https://zmk.dev/) configuration for a split Sofle keyboard running on `nice!nano` controllers. Includes GitHub Actions firmware builds and a local Docker build script that publishes versioned `.uf2` releases with semantic keymap diffs.

## Hardware and enabled features

- **Board:** `nice_nano//zmk` (`sofle_left` and `sofle_right` shields in `build.yaml`)
- **Rotary encoders:** Enabled via `CONFIG_EC11=y` and `CONFIG_EC11_TRIGGER_GLOBAL_THREAD=y`
- **RGB underglow:** Disabled by default (`CONFIG_ZMK_RGB_UNDERGLOW=y` is commented out in `config/sofle.conf`)
- **Mouse pointing and scrolling:** Enabled via `CONFIG_ZMK_POINTING=y`
- **Bluetooth:** TX power raised to +8 dBm (`CONFIG_BT_CTLR_TX_PWR_PLUS_8=y`) with experimental BLE connections (`CONFIG_ZMK_BLE_EXPERIMENTAL_CONN=y`)
- **OLED display:** Disabled by default (`CONFIG_ZMK_DISPLAY=y` is commented out in `config/sofle.conf`)

## Keymap overview

The keymap in `config/sofle.keymap` defines four layers tuned for macOS:

| Layer | Activation | Highlights |
| --- | --- | --- |
| `default` | Base layer | QWERTY layout, tap-hold `ESC`/`LCTRL`, mute on left encoder click, macOS lock screen (`LC(LG(Q))`) on right encoder click, volume on left encoder turn, mouse scroll on right encoder turn |
| `lower` | Hold `LOWER` | `F1` to `F12`, left-hand numpad, right-hand brackets and symbols, launcher shortcut (`LG(LA(SPACE))`), `PG_UP`/`PG_DN` on right encoder turn |
| `raise` | Hold `RAISE` | Bluetooth profile switching (`BT_SEL 0` to `4`, `BT_CLR`), media and brightness controls, screenshot (`LS(LG(NUMBER_4))`), macOS copy/paste/undo/redo, vim-style arrows (`H`/`J`/`K`/`L`), `Home`/`End`/`PgUp`/`PgDn`, mouse-snap shortcut (`LC(LA(LG(M)))`) on right encoder click |
| `adjust` | Hold `LOWER` + `RAISE` | Bluetooth controls, external power toggle, RGB underglow controls, and the `accute_a` Unicode macro |

## Repository layout

- `build.yaml`: Build matrix for GitHub Actions (`sofle_left` and `sofle_right` on `nice_nano//zmk`).
- `config/sofle.keymap`: Layers, encoder bindings, scroll behavior, and macros.
- `config/sofle.conf`: Kconfig feature flags.
- `config/west.yml`: West manifest importing `zmkfirmware/zmk` (`main`).
- `scripts/zmk-build.sh`: Local Docker build script and GitHub Releases publisher.
- `.github/workflows/build.yml`: Reusable upstream ZMK GitHub Actions workflow.

## Build firmware with GitHub Actions

GitHub Actions builds firmware automatically on every push and pull request, or when triggered manually from the Actions tab.

1. Fork this repository and edit `config/sofle.keymap`, `config/sofle.conf`, or `build.yaml`.
2. Push your changes or trigger the **build** workflow manually in GitHub Actions.
3. Download the `firmware` zip artifact from the completed workflow run and extract the `.uf2` files.

## Build and publish firmware locally

`scripts/zmk-build.sh` builds firmware inside the `zmkfirmware/zmk-build-arm:stable` Docker container using a persistent West cache volume (`zmk-config-west-cache`). If Docker is not running and Colima is installed, the script starts Colima automatically.

### Prerequisites

- Docker (or Colima on macOS)
- Python 3 (used to generate `firmware/manifest.json`)
- GitHub CLI (`gh`) authenticated to your account, only when publishing releases with `--publish` or `--publish-only`

### Build commands

Run the script from the repository root.

Build both halves locally (outputs `firmware/sofle_left.uf2`, `firmware/sofle_right.uf2`, and `firmware/manifest.json`):

```sh
./scripts/zmk-build.sh
```

Build a single target (`both`, `left`, `right`, or `reset`):

```sh
./scripts/zmk-build.sh left
./scripts/zmk-build.sh reset
```

Build both halves and publish a versioned GitHub Release (`build-YYYYMMDD-HHMMSS`) plus the rolling `latest-build` tag:

```sh
./scripts/zmk-build.sh both --publish --note "Adjust scroll speed"
```

### Script options

| Flag | Description |
| --- | --- |
| `-c`, `--clean` | Force a pristine rebuild for the selected targets |
| `-u`, `--update` | Run `west update` before building |
| `-p`, `--publish` | Upload `firmware/*.uf2` and `firmware/manifest.json` to GitHub Releases |
| `--publish-only` | Upload existing `firmware/` artifacts without rebuilding |
| `-m`, `--note TEXT` | Set the release title and build note written to `manifest.json` |
| `-h`, `--help` | Show usage help |

### Environment variables

You can override script defaults with environment variables:

- `ZMK_DOCKER_IMAGE`: Docker build image (default: `zmkfirmware/zmk-build-arm:stable`).
- `ZMK_BOARD`: Target board name (default: `nice_nano//zmk`).
- `ZMK_CACHE_VOLUME`: Docker volume for West cache and build outputs (default: `zmk-config-west-cache`).
- `ZMK_RELEASE_TAG`: Rolling GitHub Release tag (default: `latest-build`).
- `ZMK_MAX_HISTORY`: Maximum number of versioned `build-*` releases to keep before pruning older ones (default: `15`).

## Flash firmware to your keyboard

You can flash the `.uf2` files in either of two ways:

- **USB copy from a computer:** Connect one keyboard half over USB, double-tap its reset button to mount the `NICENANO` bootloader drive, and copy `sofle_left.uf2` or `sofle_right.uf2` onto the drive. Repeat for the other half.
- **From an Android phone:** Use the companion [ZMK Flasher](https://github.com/LewAndrade/zmk-flasher) Android app to download published releases from this repository and flash each half directly over USB-C.

## Visual keymap editor (Doom Emacs)

This repository pairs with a custom visual Sofle keymap editor ([my-zmk-keymap.el](https://github.com/LewAndrade/dotfiles/blob/main/doom/.config/doom/lisp/my-zmk-keymap.el)) in [LewAndrade/dotfiles](https://github.com/LewAndrade/dotfiles) that renders the split layout as interactive Everforest SVGs and runs `scripts/zmk-build.sh` directly from Emacs.

## Contribute

This is a personal keyboard configuration, so forks are the best way to maintain your own layout. If you find a bug in the build script, workflow, or shared configuration, open an issue or submit a pull request against `master`.
