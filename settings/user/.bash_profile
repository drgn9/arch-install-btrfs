if [ -d "$HOME/.local/bin" ]; then
  PATH="$HOME/.local/bin:$PATH"
fi

# if [ -z "$WAYLAND_DISPLAY" ] && [ "$XDG_VTNR" = 1 ] && [ -x /usr/bin/niri-session ]; then
#     exec niri-session -l
# fi

# shellcheck source=/dev/null
[[ -f ~/.bashrc ]] && . ~/.bashrc
