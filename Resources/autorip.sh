#!/bin/bash
# autorip.sh – rippt automatisch jede eingelegte Disc mit MakeMKV und wirft sie danach aus.
#
# Aufruf:   ./autorip.sh [Mindestlänge in Sekunden]
# Beispiel: ./autorip.sh 300
# Beenden:  Ctrl+C
#
# Alle MKV-Dateien landen direkt in $OUTDIR (keine Unterordner).
# Hinweis: Das Terminal (bzw. iTerm) braucht Festplattenvollzugriff,
# dann fragt macOS nicht mehr bei jedem Titel nach.

MAKEMKVCON="${MAKEMKVCON:-/Applications/MakeMKV.app/Contents/MacOS/makemkvcon}"
# VOLUME leer lassen (VOLUME=), wenn der Zielordner nicht auf einer externen Platte liegt.
VOLUME="${VOLUME-/Volumes/Medien3}"
OUTDIR="${OUTDIR:-$VOLUME/Rips}"
MINLENGTH="${1:-600}"      # Titel kürzer als 10 Minuten (Menüs, Trailer) überspringen
POLL=10                    # Sekunden zwischen den Prüfungen auf eine neue Disc
STALL_LIMIT="${STALL_LIMIT:-600}"  # Abbruch, wenn so viele Sekunden lang nichts geschrieben wird
STALL_CHECK="${STALL_CHECK:-30}"   # Sekunden zwischen den Hänger-Prüfungen
LOG="${LOG:-$HOME/Library/Logs/autorip.log}"

# MakeMKV-Laufwerkszustände (Robot-Modus)
STATE_INSERTED=2

if [ ! -x "$MAKEMKVCON" ]; then
  echo "makemkvcon nicht gefunden: $MAKEMKVCON" >&2
  exit 1
fi

# Ohne diese Prüfung würde mkdir bei nicht eingehängter Platte
# einen Ordner auf der Systemplatte unter /Volumes anlegen.
volume_ok() {
  [ -z "$VOLUME" ] && return 0
  [ -d "$VOLUME" ] && mount | grep -q " on $VOLUME ("
}
if ! volume_ok; then
  echo "Die Platte $VOLUME ist nicht angeschlossen." >&2
  exit 1
fi
mkdir -p "$OUTDIR" || exit 1

# Only one instance: two scripts would delete each other's working folder.
LOCKDIR="${LOCKDIR:-$HOME/Library/Application Support/RipRenamer/autorip.lock}"
mkdir -p "$(dirname "$LOCKDIR")"
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  oldpid="$(cat "$LOCKDIR/pid" 2>/dev/null)"
  if [ -n "$oldpid" ] && kill -0 "$oldpid" 2>/dev/null; then
    echo "Läuft schon (PID $oldpid)." >&2
    exit 1
  fi
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" || exit 1
fi
echo $$ > "$LOCKDIR/pid"
trap 'rm -rf "$LOCKDIR"' EXIT
# The panel of RipRenamer recognises this run by the PID: an older script without this line has no output there.
[ "${PANEL:-0}" = 1 ] && echo "@START 2 $$"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG"
}

notify() {
  osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1
}

# Disc names that say nothing about the content
is_generic_label() {
  case "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')" in
    ""|TITLE|DISC|DISK|DVD|DVD_VIDEO|DVDVIDEO|DVD_VOLUME|BDMV|BLURAY|BLU-RAY|BD|VIDEO_TS|UNTITLED*|NO_LABEL) return 0 ;;
    *) return 1 ;;
  esac
}

# Gibt für das erste Laufwerk mit eingelegter Disc aus: index|label|device
find_disc() {
  "$MAKEMKVCON" -r --cache=1 info disc:9999 2>/dev/null |
    awk -F'"' -v want="$STATE_INSERTED" '
      /^DRV:/ {
        split(substr($1, 5), a, ",")       # a[1]=Index, a[2]=Zustand
        if (a[2] == want) { print a[1] "|" $4 "|" $6; exit }
      }'
}

# Zustand eines bestimmten Laufwerks
drive_state() {
  "$MAKEMKVCON" -r --cache=1 info disc:9999 2>/dev/null |
    awk -F'"' -v idx="$1" '
      /^DRV:/ { split(substr($1, 5), a, ","); if (a[1] == idx) { print a[2]; exit } }'
}

eject_disc() {
  local dev="${1/rdisk/disk}"
  if [ -n "$dev" ] && diskutil eject "$dev" >/dev/null 2>&1; then
    return 0
  fi
  drutil eject >/dev/null 2>&1
}

wait_for_removal() {
  while [ "$(drive_state "$1")" = "$STATE_INSERTED" ]; do
    sleep "$POLL"
  done
}

# Creates the working folder and proves that it can be written to. On failure the log says why.
ensure_target() {
  local err
  err="$(mkdir -p "$target" 2>&1)" && : > "$target/.probe" 2>/dev/null && rm -f "$target/.probe" && return 0
  log "FEHLER: Arbeitsordner $target nicht beschreibbar. mkdir: ${err:-ok}"
  [ "${PANEL:-0}" = 1 ] && echo "@WRITEFAIL $OUTDIR"
  log "    Benutzer: $(id)"
  log "    $(ls -ld "$OUTDIR" 2>&1)"
  log "    $(ls -ld "$target" 2>&1)"
  return 1
}

mkpid=""
trap 'echo; [ -n "$mkpid" ] && kill -TERM "$mkpid" 2>/dev/null; log "Beendet."; exit 0' INT TERM

# Mac nicht einschlafen lassen, solange das Skript läuft
caffeinate -i -w $$ &

# Start diagnostics: who runs the script and can it write to the target?
start_test="$( : > "$OUTDIR/.probe" 2>&1 && rm -f "$OUTDIR/.probe" && echo ok || echo FEHLGESCHLAGEN)"
log "Start: Benutzer $(id -un), Ziel $OUTDIR, Schreibtest: $start_test"
[ "$start_test" != ok ] && [ "${PANEL:-0}" = 1 ] && echo "@WRITEFAIL $OUTDIR"
log "Warte auf Discs … (Ziel: $OUTDIR, Mindestlänge: ${MINLENGTH}s, Beenden mit Ctrl+C)"

while true; do
  info="$(find_disc)"
  if [ -z "$info" ]; then
    sleep "$POLL"
    continue
  fi

  IFS='|' read -r idx label dev <<<"$info"
  [ -z "$label" ] && label="DISC"

  if ! volume_ok; then
    log "FEHLER: $VOLUME ist nicht angeschlossen. Disc bleibt drin."
    notify "MakeMKV – Fehler" "$VOLUME ist nicht angeschlossen"
    wait_for_removal "$idx"
    continue
  fi

  # Zuerst in einen versteckten Arbeitsordner auf derselben Platte rippen,
  # danach die fertigen Dateien direkt nach $OUTDIR verschieben (geht sofort).
  target="$OUTDIR/.autorip-tmp"
  rm -rf "$target"
  if ! ensure_target; then
    notify "MakeMKV – Fehler" "Zielordner nicht beschreibbar"
    wait_for_removal "$idx"
    continue
  fi

  log "Disc erkannt: \"$label\" in Laufwerk $idx ($dev) → $OUTDIR"
  [ "${PANEL:-0}" = 1 ] && echo "@DISC $label"
  start=$(date +%s)

  # Directly before the rip: the folder must still be there (and the log says if not).
  if [ ! -d "$target" ] && ! ensure_target; then
    wait_for_removal "$idx"
    continue
  fi
  # Rippen im Hintergrund; MakeMKV-Meldungen lesbar anzeigen und mitloggen
  "$MAKEMKVCON" -r --progress=-same --minlength="$MINLENGTH" \
      mkv "disc:$idx" all "$target" \
      > >(awk -F'"' -v logf="$LOG" -v start="$start" -v panel="${PANEL:-0}" '
          function now() { srand(); return srand() }
          function clock(sec,   h, m) {
            h = int(sec / 3600); m = int((sec % 3600) / 60); sec = sec % 60
            return sprintf("%d:%02d:%02d", h, m, sec)
          }
          /^MSG:/ && panel == 1 { printf "    %s\n", $2; print "    " $2 >> logf; fflush(logf); fflush(); lastpct = -1; next }
          /^MSG:/ { printf "\r\033[K    %s\n", $2; print "    " $2 >> logf; fflush(logf); lastpct = -1; next }
          # Breite des Terminalfensters (alle 2 s neu, falls das Fenster
          # verkleinert wird). Bricht die Zeile um, überschreibt \r nur die
          # letzte Teilzeile und der Balken landet jedes Mal in einer neuen Zeile.
          function termcols(t,   cmd, line, a) {
            if (t - colst < 2 && cols > 0) return cols
            colst = t
            cmd = "stty size </dev/tty 2>/dev/null"
            line = ""; cmd | getline line; close(cmd)
            if (split(line, a, " ") == 2 && a[2] + 0 > 0) cols = a[2] + 0
            else if (cols <= 0) cols = 80
            return cols
          }
          /^PRGV:/ {
            split(substr($0, 6), p, ",")        # p[2]=gesamt, p[3]=Maximum
            if (p[3] <= 0) next
            frac = p[2] / p[3]
            pct = int(frac * 100)
            t = now(); el = t - start
            if (pct == lastpct && t == lastt) next
            lastpct = pct; lastt = t
            if (panel == 1) {
              # One line per update for the app: percent, elapsed seconds, remaining seconds (-1: unknown)
              printf "@PROGRESS %d %d %d\n", pct, el, (frac >= 0.01 && el >= 15) ? el / frac - el : -1
              fflush()
              next
            }
            eta = (frac >= 0.01 && el >= 15) ? "~" clock(el / frac - el) : "-:--:--"
            # Nur ASCII im Text, damit length() Zeichen = Spalten zählt
            txt = sprintf(" %3d%%  Laufzeit %s  Restzeit %s", pct, clock(el), eta)
            room = termcols(t) - 1 - 2          # 1 Spalte Reserve, 2 Einrückung
            if (room - length(txt) < 10)
              txt = sprintf(" %3d%%  %s  Rest %s", pct, clock(el), eta)
            if (room - length(txt) < 10)
              txt = sprintf(" %3d%%  Rest %s", pct, eta)
            w = room - length(txt); if (w > 30) w = 30
            bar = ""
            if (w >= 5) {
              n = int(frac * w)
              for (i = 0; i < w; i++) bar = bar (i < n ? "█" : "░")
            } else sub(/^ /, "", txt)
            printf "\r\033[K  %s%s", bar, substr(txt, 1, room > 1 ? room : 1)
            fflush()
          }
          END { if (panel != 1) printf "\r\033[K" }') 2>&1 &
  mkpid=$!

  # Hänger-Schutz: wächst der Arbeitsordner STALL_LIMIT Sekunden lang nicht,
  # wird MakeMKV abgebrochen (z. B. bei einer zerkratzten Stelle auf der Disc).
  stalled=0
  last_size=-1
  last_change=$(date +%s)
  while kill -0 "$mkpid" 2>/dev/null; do
    sleep "$STALL_CHECK"
    kill -0 "$mkpid" 2>/dev/null || break
    size=$(du -sk "$target" 2>/dev/null | cut -f1)
    now=$(date +%s)
    if [ "$size" != "$last_size" ]; then
      last_size=$size
      last_change=$now
    elif [ $((now - last_change)) -ge "$STALL_LIMIT" ]; then
      stalled=1
      log "HÄNGER: seit $((STALL_LIMIT / 60)) Min. wird nichts mehr geschrieben (Disc beschädigt/verschmutzt?). Breche ab …"
      kill -TERM "$mkpid" 2>/dev/null
      for _ in 1 2 3 4 5 6; do
        sleep 5
        kill -0 "$mkpid" 2>/dev/null || break
      done
      if kill -0 "$mkpid" 2>/dev/null; then
        kill -KILL "$mkpid" 2>/dev/null
        log "MakeMKV reagiert nicht – warte, bis das Laufwerk den Lesevorgang aufgibt …"
      fi
      break
    fi
  done
  wait "$mkpid"
  rc=$?
  mkpid=""

  # Bei einem Hänger ist die zuletzt geschriebene Datei unvollständig
  partial=""
  if [ "$stalled" -eq 1 ]; then
    partial="$(ls -t "$target"/*.mkv 2>/dev/null | head -n 1)"
  fi

  mins=$(( ($(date +%s) - start) / 60 ))
  # Fertige Dateien nach $OUTDIR verschieben; nichts überschreiben.
  # 1) Namen bestimmen: generische Namen (title_tNN.mkv) bekommen den Disc-Namen.
  # 2) Kollisionen: die ganze Disc bekommt " #2", " #3" ... (erste freie Nummer).
  disc_base=""
  if ! is_generic_label "$label"; then
    disc_base="$label"
  fi
  disc_base="$(printf '%s' "$disc_base" | tr '/:' '--')"

  stems=(); tails=(); srcs=()
  for f in "$target"/*.mkv; do
    [ -f "$f" ] || continue
    name="$(basename "$f")"
    if [ "$f" = "$partial" ]; then
      name="${name%.mkv}_UNVOLLSTAENDIG.mkv"
      log "    Unvollständig: $name"
    fi
    if [[ "$name" =~ ^(.*)(_t[0-9]+.*\.mkv)$ ]]; then
      stem="${BASH_REMATCH[1]}"; tail="${BASH_REMATCH[2]}"
    else
      stem="${name%.mkv}"; tail=".mkv"
    fi
    if [ "$stem" = "title" ] && [ -n "$disc_base" ]; then
      stem="$disc_base"
    fi
    srcs+=("$f"); stems+=("$stem"); tails+=("$tail")
  done

  copy=1
  while :; do
    clash=0
    i=0
    while [ "$i" -lt "${#srcs[@]}" ]; do
      cand="${stems[$i]}"
      [ "$copy" -gt 1 ] && cand="$cand #$copy"
      [ -e "$OUTDIR/$cand${tails[$i]}" ] && clash=1
      i=$((i + 1))
    done
    [ "$clash" -eq 0 ] && break
    copy=$((copy + 1))
  done

  count=0
  i=0
  while [ "$i" -lt "${#srcs[@]}" ]; do
    cand="${stems[$i]}"
    [ "$copy" -gt 1 ] && cand="$cand #$copy"
    dest="$OUTDIR/$cand${tails[$i]}"
    mv "${srcs[$i]}" "$dest" && count=$((count + 1)) && log "    → $(basename "$dest")"
    i=$((i + 1))
  done
  rm -rf "$target"

  if [ "$stalled" -eq 1 ]; then
    log "ABGEBROCHEN bei \"$label\" wegen Hänger ($count Dateien gesichert). Disc bleibt drin – bitte reinigen."
    notify "MakeMKV – Hänger" "$label: Lesefehler, Rip abgebrochen"
  elif [ "$rc" -eq 0 ] && [ "$count" -gt 0 ]; then
    log "Fertig: \"$label\" – $count Titel in $mins Min. Werfe Disc aus."
    notify "MakeMKV" "Fertig: $label ($count Titel)"
    eject_disc "$dev"
  else
    log "FEHLER bei \"$label\" (Exit-Code $rc, $count Dateien). Disc bleibt drin – bitte prüfen."
    notify "MakeMKV – Fehler" "$label konnte nicht gerippt werden"
  fi

  # Erst weitermachen, wenn die Disc entnommen wurde (verhindert doppeltes Rippen)
  log "Warte, bis die Disc entnommen wird …"
  wait_for_removal "$idx"
  log "Bereit für die nächste Disc."
done
