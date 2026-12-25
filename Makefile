COMMON_STOW_FOLDERS=tmux herdr pi starship bin vrapperrc yazi zathura lazygit nvim-vscode task nvim mise miu agents atuin direnv diffnav gh-dash agent-deck wtf delta git plannotator rex rexboard
MACOS_STOW_FOLDERS=zsh kitty skhd yabai borders ghostty claude codex grok cursor hammerspoon karabiner rift vscode launchd gopass gnupg
# Portable extras for Linux. Do not auto-stow `grok`: the Grok TUI installer owns ~/.grok.
# Opt in with `make stow-grok` after backing up auth.json / sessions.
LINUX_STOW_EXTRAS=kitty claude codex cursor gopass shell-linux ghostty sway waybar wofi mako kanata
ALL_STOW_FOLDERS=$(sort $(COMMON_STOW_FOLDERS) $(MACOS_STOW_FOLDERS) $(LINUX_STOW_EXTRAS))
PLATFORM ?= $(shell uname -s)
ifneq ($(filter Darwin macos,$(PLATFORM)),)
STOW_FOLDERS=$(COMMON_STOW_FOLDERS) $(MACOS_STOW_FOLDERS)
else
STOW_FOLDERS=$(COMMON_STOW_FOLDERS) $(LINUX_STOW_EXTRAS)
endif
SHELL := /bin/bash
# This machine's private overlay (host names, client dirs, work identities), stowed after the
# public packages when present. See scripts/stow-overlay.sh.
DOTFILES_OVERLAY ?= $(HOME)/.dotfiles-overlay
export DOTFILES_OVERLAY

.PHONY: setup rex-hooks rex-hooks-apply help stow-folders stow-install stow-uninstall stow-status setup-herdr setup-tinycast setup-rex setup-rex-linux release test ci-test validate deps platform-test script-test linux-deps linux-desktop linux-homelab bootstrap-linux ensure-home-repos

help:
	@echo "Dotfiles Management"
	@echo ""
	@echo "Installation:"
	@echo "  make setup           - Everything: packages, all dotfiles, app settings"
	@echo "  make stow-install    - Install all dotfiles (conflicting files go to ~/.dotfiles-backup/)"
	@echo "  make stow-uninstall  - Remove all dotfiles"
	@echo "  make stow-status     - Check installation status"
	@echo "  make stow-<tool>     - Install specific tool"
	@echo "  make unstow-<tool>   - Remove specific tool"
	@echo "  make ensure-home-repos - Clone/migrate ~/firstmate (Mac + Linux)"
	@echo "  make linux-deps      - User-space Linux CLI bootstrap (no sudo)"
	@echo "  make linux-desktop   - Sway/Ghostty/waybar desktop (sudo optional)"
	@echo "  make linux-homelab   - disks, never-sleep, ssh :2222, clone hot repos"
	@echo "  make bootstrap-linux - linux-deps + stow-install"
	@echo "  make setup-herdr     - Install Herdr's Droid integration"
	@echo "  make setup-tinycast  - Apply Tinycast hotkeys, Quick Actions, audio, and sysmon"
	@echo "  make rex-hooks       - Show what rexboard hooks install and the title spinner merge would change"
	@echo "  make rex-hooks-apply - Install them (stow-rex runs this too)"
	@echo ""
	@echo "Testing:"
	@echo "  make test            - Run all tests"
	@echo "  make validate        - Validate syntax"
	@echo "  make deps            - Check dependencies"
	@echo "  make platform-test   - Test platform compatibility"
	@echo ""
	@echo "Maintenance:"
	@echo "  make export-aliases  - Export atuin aliases"
	@echo "  make import-aliases  - Import atuin aliases"
	@echo "  make backup-aliases  - Backup and commit aliases"
	@echo "  make release         - Merge the pending release PR, then pull on every Mac in hosts.json"

stow-folders:
	@printf '%s\n' $(STOW_FOLDERS)

stow-install:
	@$(if $(filter pi,$(STOW_FOLDERS)),echo "Stowing pi (home layout)"; ./scripts/pi-home-layout.sh)
	@./scripts/stow-package.sh $(filter-out pi,$(STOW_FOLDERS))
	@./scripts/stow-overlay.sh
	@$(if $(filter rex,$(STOW_FOLDERS)),$(REX_HOOKS_APPLY))
	@$(MAKE) ensure-home-repos

# One command for a whole machine: packages, every dotfile, then the app settings.
# The app steps need their app installed (and Rex needs Tailscale), so they warn instead of failing.
ifneq ($(filter Darwin macos,$(PLATFORM)),)
setup:
	@./scripts/macos-deps.sh
	@$(MAKE) stow-install
	@./scripts/macos-desktop-keys.sh
	@yabai --start-service && skhd --start-service || echo "warning: window manager services did not start"
	@./scripts/rex-setup.sh || echo "warning: setup-rex skipped; rerun make setup-rex"
	@./scripts/tinycast-setup.sh || echo "warning: setup-tinycast skipped; rerun make setup-tinycast"
	@echo "Setup complete. Open a new shell (exec zsh)."
	@echo "Allow yabai, skhd, Hammerspoon and Tinycast in System Settings > Privacy & Security > Accessibility,"
	@echo "then run: yabai --start-service; skhd --start-service (both exit until they are allowed)."
else
setup: bootstrap-linux
endif

ensure-home-repos:
	@./dotfiles/bin/.local/bin/ensure-home-managed-repos

stow-uninstall stow-clean:
	@for folder in $(STOW_FOLDERS); do \
		if [ "$$folder" = pi ]; then \
			echo "Unstowing pi (home layout)"; \
			./scripts/pi-home-layout.sh --uninstall; \
		else \
			echo "Unstowing $$folder"; \
			(cd dotfiles && stow -t $(HOME) -D $$folder 2>/dev/null || true); \
		fi; \
	done

stow-status:
	@echo "Checking stow status..."
	@cd dotfiles && for folder in $(STOW_FOLDERS); do \
		if stow -t $(HOME) -n -v $$folder 2>&1 | grep -q "LINK:"; then \
			echo "✓ $$folder is installed"; \
		else \
			echo "✗ $$folder is not installed"; \
		fi; \
	done

# Individual tool targets
define make-stow-target
stow-$(1):
	@./scripts/stow-package.sh $(1)
	@./scripts/stow-overlay.sh $(1)

unstow-$(1):
	@echo "Unstowing $(1)..."
	@cd dotfiles && stow -t $(HOME) -D $(1) 2>/dev/null || true
endef

$(foreach tool,$(filter-out pi rex,$(ALL_STOW_FOLDERS)),$(eval $(call make-stow-target,$(tool))))

# Rex config, then the agent hooks (rex-hooks-apply).
stow-rex:
	@./scripts/stow-package.sh rex
	@./scripts/stow-overlay.sh rex rex-linux
	@$(REX_HOOKS_APPLY)

unstow-rex:
	@echo "Unstowing rex..."
	@cd dotfiles && stow -t $(HOME) -D rex 2>/dev/null || true

# rexboard's hooks for Claude Code, Codex and pi, then the title spinner merged into the live
# Claude settings and the Rex status hook into cursor's hooks.json; both are rewritten at runtime
# and hold private entries, so they are never stowed. rex-hooks shows the changes; -apply writes them.
REX_HARNESSES=claude cursor
REXBOARD_HOOKS=if rexboard hooks --help >/dev/null 2>&1; then rexboard hooks install $(1) claude codex pi; \
	else echo "rexboard with hooks is not on PATH: install or upgrade it (brew install vanducng/tap/rexboard, or its install.sh); skipping its hooks"; fi
REX_HOOKS_APPLY=$(call REXBOARD_HOOKS,); for h in $(REX_HARNESSES); do ./dotfiles/bin/.local/bin/rex-hooks-sync $$h --apply; done
rex-hooks:
	@$(call REXBOARD_HOOKS,--dry-run)
	@for h in $(REX_HARNESSES); do ./dotfiles/bin/.local/bin/rex-hooks-sync $$h; done

rex-hooks-apply:
	@$(REX_HOOKS_APPLY)

stow-pi:
	@echo "Stowing pi (home layout)..."
	@./scripts/pi-home-layout.sh

unstow-pi:
	@echo "Unstowing pi (home layout)..."
	@./scripts/pi-home-layout.sh --uninstall

linux-deps:
	@./scripts/linux-deps.sh

linux-desktop:
	@./scripts/linux-desktop.sh

# The homelab box's bootstrap is host-specific, so it lives in the overlay.
linux-homelab:
	@test -x "$(DOTFILES_OVERLAY)/scripts/linux-homelab.sh" || { echo "no linux-homelab in the overlay at $(DOTFILES_OVERLAY)"; exit 1; }
	@"$(DOTFILES_OVERLAY)/scripts/linux-homelab.sh"

bootstrap-linux: linux-deps stow-install
	@echo "Linux bootstrap complete. source ~/.config/shell/linux.sh"

setup-tinycast:
	@./scripts/tinycast-setup.sh

setup-rex:
	@./scripts/rex-setup.sh

setup-rex-linux:
	@./scripts/rex-linux-setup.sh

release:
	@./scripts/release.sh

setup-herdr:
	@command -v herdr >/dev/null || { echo "herdr is required"; exit 1; }
	@command -v droid >/dev/null || { echo "droid is required"; exit 1; }
	@herdr integration install droid
	@herdr config check
	@herdr integration status | grep '^droid:'

# CI/CD Testing
TEST_TARGETS := test ci-test validate deps platform-test script-test
# The tests run tools under a temporary HOME, where mise has neither installs nor trust records, so a mise shim
# (python3 in rex-hooks-sync) stops on an untrusted mise.toml. Keep the caller's installs, trust only this repo's
# mise.toml, and read no config above the repo (a worktree inside another mise project).
$(TEST_TARGETS): export MISE_DATA_DIR := $(or $(MISE_DATA_DIR),$(or $(XDG_DATA_HOME),$(HOME)/.local/share)/mise)
$(TEST_TARGETS): export MISE_TRUSTED_CONFIG_PATHS := $(CURDIR)
$(TEST_TARGETS): export MISE_CEILING_PATHS := $(abspath $(CURDIR)/..)
# A pi session exports PI_WRAPPER_ACTIVE to every command it runs, which makes the pi wrapper skip Pi's managed install;
# the wrapper treats empty as unset (make 3.81, macOS's, has no target-specific unexport).
$(TEST_TARGETS): export PI_WRAPPER_ACTIVE :=

# make test checks this host's tools (deps), then the repo. CI runs only the repo's checks, make ci-test: deps lists a
# workstation's own tools, which a runner does not have (.github/workflows/test.yml).
test: deps ci-test
	@echo "All tests passed!"

ci-test: validate platform-test script-test

validate:
	@./scripts/ci/validate.sh

deps:
	@./scripts/ci/check-dependencies.sh

platform-test:
	@./scripts/ci/test-platforms.sh

script-test:
	@./scripts/ci/test-agent-statusline.sh
	@./scripts/ci/test-git-sync-repos.sh
	@./scripts/ci/test-rex-agent-status.sh
	@./scripts/ci/test-rex-title-spinner.sh
	@python3 ./scripts/ci/test-rex-pane-titles.py
	@./scripts/ci/test-rex-hooks-sync.sh
	@./scripts/ci/test-rex-layout.sh
	@$$(command -v luajit || command -v lua) ./scripts/ci/test-rex-actions.lua "$(CURDIR)"
	@$$(command -v luajit || command -v lua) ./scripts/ci/test-rex-jump-mark.lua "$(CURDIR)"
	@./scripts/ci/test-rex-project-picker.sh
	@./scripts/ci/test-rexboard-openrig.sh
	@./scripts/ci/test-herdr-fingers.sh
	@./scripts/ci/test-herdr-agents.sh
	@./scripts/ci/test-herdr-pane-rename.sh
	@./scripts/ci/test-herdr-open-pr.sh
	@./scripts/ci/test-herdr-tab-renumber.sh
	@./scripts/ci/test-herdr-home.sh
	@./scripts/ci/test-herdr-sessions.sh
	@./scripts/ci/test-droid-moshi-notify.sh
	@./scripts/ci/test-pi-config.sh
	@./scripts/ci/test-pi-wrapper.sh
	@./scripts/ci/test-pi-board-bridge.sh
	@./scripts/ci/test-pi-tool-aliases.sh
	@./scripts/ci/test-pi-model-label.sh
	@./scripts/ci/test-pi-statusline-load.sh
	@./scripts/ci/test-pi-home-layout.sh
	@./scripts/ci/test-cursor-config.sh
	@./scripts/ci/test-grok-config.sh
	@./scripts/ci/test-cli-proxy-gui-env.sh
	@./scripts/ci/test-ccx.sh
	@./scripts/ci/test-cli-proxy-models-skill.sh
	@./scripts/ci/test-gpg-lazygit.sh
	@./scripts/ci/test-nvim-jsonl.sh
	@./scripts/ci/test-linux-bootstrap.sh
	@./scripts/ci/test-yazi-config.sh
	@./scripts/ci/test-audio-switch.sh
	@./scripts/ci/test-tailscale-toggle.sh
	@./scripts/ci/test-yabai-layout.sh
	@./scripts/ci/test-sysmon.sh
	@./scripts/ci/test-tmux-fingers-conf.sh
	@./scripts/ci/test-release-manifest.sh
	@./scripts/ci/test-release.sh
	@./scripts/ci/test-stow-package-check.sh
	@./scripts/ci/test-stow-overlay.sh

install-test:
	@./scripts/ci/test-install.sh

# Docker testing
docker-test-ubuntu:
	@docker build -t dotfiles-test:ubuntu -f tests/ci/Dockerfile.ubuntu .
	@docker run --rm dotfiles-test:ubuntu

docker-test-arch:
	@docker build -t dotfiles-test:arch -f tests/ci/Dockerfile.arch .
	@docker run --rm dotfiles-test:arch

docker-test: docker-test-ubuntu docker-test-arch

# Atuin alias management
export-aliases:
	@./scripts/export-atuin-aliases.sh

import-aliases:
	@./scripts/import-atuin-aliases.sh

# Backup aliases before any major changes
backup-aliases: export-aliases
	@git add dotfiles/atuin/.config/atuin/aliases.sh
	@git commit -m "backup: export current atuin aliases" || true
