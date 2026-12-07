.PHONY: all update lint format build install notification-plugin

FORGE ?= forge

all: install

update:
	$(FORGE) update

lint:
	$(FORGE) clippy --all-targets -- -D warnings

format:
	$(FORGE) fmt --all

build:
	$(FORGE) build --release

notification-plugin:
	$(FORGE) build --release --locked -p apos_notification_helpers
	cmake -S notifications/qml -B target/notifications/qml \
		-DCMAKE_BUILD_TYPE=Release -DAPOS_STATIC_LIB="$(CURDIR)/target/release/libapos_notification_helpers.a"
	cmake --build target/notifications/qml
	cmake --install target/notifications/qml --prefix "$(CURDIR)/target/notification_plugin"

install:
	mkdir -p target
	nix build --no-write-lock-file --no-update-lock-file $(if $(filter 1,$(APOS_SYNC_OFFLINE)),--offline) ..#apos-runtime --out-link target/runtime
	@echo "==> Stopping running daemons before install..."
	@if systemctl --user cat apos-battery-automation.service >/dev/null 2>&1; then \
		systemctl --user stop apos-battery-automation.service; \
	fi
	@for daemon in battery_daemon wallpaper_thumb_watcher screentime_daemon screensaver_inhibit mtp_notify; do \
		pkill -u "$$(id -u)" -f "^([^[:space:]]*/)?$$daemon([[:space:]]|$$)" 2>/dev/null || true; \
	done
	@sleep 0.5
	mkdir -p "$(HOME)/.local/bin"
	@for helper in screentime_daemon screensaver_inhibit get_screentime_status check_daemons mtp_notify update_t3code sd_gen load_secrets; do \
		ln -sfn "$(CURDIR)/target/runtime/libexec/apos/$$helper" "$(HOME)/.local/bin/$$helper" || exit; \
	done

	@echo "==> Restarting daemons..."
	@if systemctl --user cat apos-battery-automation.service >/dev/null 2>&1; then \
		systemctl --user start apos-battery-automation.service; \
	else \
		uwsm app -t service -- ~/.config/quickshell/battery_popup/battery_daemon >/dev/null 2>&1 || true; \
	fi
	@uwsm app -t service -- ~/.config/quickshell/wallpaper_switcher/wallpaper_thumb_watcher >/dev/null 2>&1 || true
	@uwsm app -t service -- ~/.local/bin/screentime_daemon >/dev/null 2>&1 || true
	@if systemctl --user cat apos-screensaver-inhibit.service >/dev/null 2>&1; then \
		systemctl --user restart apos-screensaver-inhibit.service; \
	else \
		uwsm app -t service -- ~/.local/bin/screensaver_inhibit >/dev/null 2>&1 || true; \
	fi
	@uwsm app -t service -- ~/.local/bin/mtp_notify >/dev/null 2>&1 || true
	@echo "==> Install complete."
