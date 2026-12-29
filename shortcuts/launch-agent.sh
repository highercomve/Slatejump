set -eu

operation=$1
user_home=$2
helper=$3
config=$4
app=$5
label=io.github.highercomve.Slatejump.Shortcut
domain="gui/$(/usr/bin/id -u)"
service="$domain/$label"
agents="$user_home/Library/LaunchAgents"
plist="$agents/$label.plist"
log_dir="$user_home/Library/Logs/Slatejump"

stop() {
    if /bin/launchctl print "$service" >/dev/null 2>&1; then
        /bin/launchctl bootout "$service"
    fi
}

case "$operation" in
    install)
        /bin/launchctl print "$domain" >/dev/null
        /bin/mkdir -p "$agents" "$log_dir"
        stage=$(/usr/bin/mktemp -d "$agents/.slatejump-shortcut.XXXXXX")
        trap '/bin/rm -rf "$stage"' EXIT
        next="$stage/$label.plist"
        /usr/bin/plutil -create xml1 "$next"
        /usr/bin/plutil -insert Label -string "$label" "$next"
        /usr/bin/plutil -insert ProgramArguments -array "$next"
        /usr/bin/plutil -insert ProgramArguments.0 -string "$helper" "$next"
        /usr/bin/plutil -insert ProgramArguments.1 -string listen "$next"
        /usr/bin/plutil -insert ProgramArguments.2 -string "$config" "$next"
        /usr/bin/plutil -insert ProgramArguments.3 -string "$app" "$next"
        /usr/bin/plutil -insert RunAtLoad -bool YES "$next"
        /usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$next"
        /usr/bin/plutil -insert StandardErrorPath -string "$log_dir/shortcut.log" "$next"
        /usr/bin/plutil -lint "$next" >/dev/null
        if [ -f "$plist" ]; then /bin/cp "$plist" "$stage/previous.plist"; fi
        stop
        /bin/mv "$next" "$plist"
        if ! /bin/launchctl bootstrap "$domain" "$plist"; then
            if [ -f "$stage/previous.plist" ]; then
                /bin/mv "$stage/previous.plist" "$plist"
                /bin/launchctl bootstrap "$domain" "$plist" || true
            else
                /bin/rm "$plist"
            fi
            exit 1
        fi
        printf 'Loaded Slatejump shortcut. Use status to check the login helper.\n'
        ;;
    remove)
        /bin/launchctl print "$domain" >/dev/null
        stop
        /bin/rm -f "$plist"
        ;;
    status)
        /bin/launchctl print "$service"
        ;;
    *)
        exit 1
        ;;
esac
