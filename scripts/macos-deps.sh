#!/usr/bin/env bash
set -euo pipefail

# Tools the stowed configs drive.
brew install stow mise direnv zoxide starship ripgrep fd lazygit git-delta yazi gopass pinentry-mac
brew install --cask ghostty kitty karabiner-elements hammerspoon

# Homebrew refuses formulae from an untrusted third-party tap.
desktop_formulae=(asmvik/formulae/yabai asmvik/formulae/skhd felixkratz/formulae/borders)
if brew help trust >/dev/null 2>&1; then
  brew trust --formula "${desktop_formulae[@]}"
fi
brew install "${desktop_formulae[@]}"

brew install obsidian
brew install fzf
brew install zsh-syntax-highlighting

# Desktop app is required for CLI biometric unlock; without it `op signin`
# sessions die after 30 minutes of inactivity and cannot be extended.
brew install --cask 1password
brew install --cask 1password-cli
brew install firefox
brew install istat-menus
brew install docker
brew install docker-compose
brew install trash
brew install the_silver_searcher
brew install tree
brew install yt-dlp
brew install jsonpp
brew install jq

brew install eza
brew install z

# spark, fantastical, cardhop, shush, kaleidoscope

brew install whatsapp
# brew install alt-tab
brew install neovim
brew install --cask font-hasklug-nerd-font font-jetbrains-mono-nerd-font

kitty_terminfo="/Applications/kitty.app/Contents/Resources/kitty/terminfo/kitty.terminfo"
if [[ -r "$kitty_terminfo" ]]; then
  mkdir -p "${HOME}/.terminfo"
  tic -x -o "${HOME}/.terminfo" "$kitty_terminfo"
fi

brew install fnm
brew install tmux
brew install tmux-fingers
brew install rust
brew install switchaudio-osx
brew install blueutil
brew install btop
brew install dua-cli

# Core dependencies intentionally fail fast; Tinycast below is the only optional, guarded step.
# Only Tinycast is guarded with a warning, everything else should abort on failure.
# Tinycast launcher (Raycast replacement). Apple silicon, macOS 26+.
brew install --cask tinycast || echo "warning: Tinycast install failed; continuing with core dependencies" >&2
