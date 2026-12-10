{
  config,
  lib,
  pkgs,
  globalArgs,
  ...
}:
{
  environment.interactiveShellInit = ''
    # ------------------------------------------------------------------
    # Convert-VideoToGif (converted to Bash)
    # ------------------------------------------------------------------
    function convert-video-to-gif() {
      local url=""
      local output_path=""
      local fps=12
      local width=480
      local start_time=""
      local duration=""
      local crop=""
      local dither="bayer"
      local colors=32
      local stats_mode="diff"
      local no_optimize=false
      local lossy=190
      local keep_video=false

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --url) url="$2"; shift 2 ;;
          --output|-o) output_path="$2"; shift 2 ;;
          --fps) fps="$2"; shift 2 ;;
          --width) width="$2"; shift 2 ;;
          --start-time) start_time="$2"; shift 2 ;;
          --duration) duration="$2"; shift 2 ;;
          --crop) crop="$2"; shift 2 ;;
          --dither) dither="$2"; shift 2 ;;
          --colors) colors="$2"; shift 2 ;;
          --stats-mode) stats_mode="$2"; shift 2 ;;
          --no-optimize) no_optimize=true; shift ;;
          --lossy) lossy="$2"; shift 2 ;;
          --keep-video) keep_video=true; shift ;;
          *) url="$1"; shift ;;
        esac
      done

      if [[ -z "$url" ]]; then
        echo "Usage: convert-video-to-gif <URL> [options]" >&2
        return 1
      fi

      local ytdlp ffmpeg
      ytdlp=$(command -v yt-dlp) || { echo "yt-dlp not found" >&2; return 1; }
      ffmpeg=$(command -v ffmpeg) || { echo "ffmpeg not found" >&2; return 1; }

      if [[ -z "$output_path" ]]; then
        echo "Resolving video title..."
        local title_file
        title_file=$("$ytdlp" --no-playlist --get-filename -o "%(title)s.%(ext)s" -- "$url")
        if [[ $? -ne 0 || -z "$title_file" ]]; then
          echo "Could not resolve video title." >&2
          return 1
        fi
        local video_title
        video_title=$(basename "$title_file" | sed 's/\.[^.]*$//')
        output_path="$(pwd)/''${video_title}.gif"
      fi

      output_path=$(realpath "$output_path")
      local out_dir
      out_dir=$(dirname "$output_path")
      mkdir -p "$out_dir"

      local temp_dir
      temp_dir=$(mktemp -d -t gifconv_XXXXXX)

      cleanup() {
        if [[ "$keep_video" == "true" ]]; then
          echo "Source kept in: $temp_dir"
        else
          rm -rf "$temp_dir"
        fi
      }
      trap cleanup EXIT

      echo "Downloading: $url"
      "$ytdlp" --no-playlist --merge-output-format mp4 -o "$temp_dir/video.%(ext)s" -- "$url"
      if [[ $? -ne 0 ]]; then
        echo "yt-dlp failed." >&2
        return 1
      fi

      local video_file
      video_file=$(find "$temp_dir" -maxdepth 1 -type f -name 'video.*' | head -n1)
      if [[ -z "$video_file" ]]; then
        echo "Downloaded video file not found." >&2
        return 1
      fi

      local palette="$temp_dir/palette.png"
      local crop_filter=""
      [[ -n "$crop" ]] && crop_filter="crop=$crop,"
      local fps_filter="fps=$fps"
      local scale_filter="scale=''${width}:-1:flags=lanczos"
      local base="''${crop_filter}''${fps_filter},''${scale_filter}"

      local seek_args=()
      [[ -n "$start_time" ]] && seek_args+=("-ss" "$start_time")
      [[ -n "$duration" ]] && seek_args+=("-t" "$duration")

      echo "Building palette (colors=$colors, stats=$stats_mode)..."
      "$ffmpeg" -y "''${seek_args[@]}" -i "$video_file" \
        -vf "''${base},palettegen=max_colors=''${colors}:stats_mode=$stats_mode" "$palette"
      if [[ $? -ne 0 ]]; then
        echo "Palette generation failed." >&2
        return 1
      fi

      echo "Rendering GIF (fps=$fps, width=$width, dither=$dither)..."
      "$ffmpeg" -y "''${seek_args[@]}" -i "$video_file" -i "$palette" \
        -lavfi "''${base}[x];[x][1:v]paletteuse=dither=$dither" -loop 0 "$output_path"
      if [[ $? -ne 0 ]]; then
        echo "GIF rendering failed." >&2
        return 1
      fi

      if [[ "$no_optimize" != "true" ]]; then
        local gifsicle
        gifsicle=$(command -v gifsicle) || {
          echo "gifsicle not found - skipping optimization." >&2
          return 0
        }
        echo "Optimizing with gifsicle (lossy=$lossy, colors=$colors)..."
        local tmp="''${output_path}.opt.gif"
        "$gifsicle" -O3 --lossy="$lossy" --colors "$colors" -o "$tmp" "$output_path"
        if [[ $? -eq 0 && -f "$tmp" ]]; then
          mv -f "$tmp" "$output_path"
        else
          rm -f "$tmp"
          echo "gifsicle failed; keeping unoptimized GIF." >&2
        fi
      fi

      local final_size
      final_size=$(stat -c%s "$output_path" 2>/dev/null || stat -f%z "$output_path")
      echo "Created $output_path ($((final_size / 1024)) KB)"
    }

    # ------------------------------------------------------------------
    # Get-ImageFromVideoUrl (converted to Bash)
    # ------------------------------------------------------------------
    function get-image-from-video-url() {
      local url=""
      local output_path=""

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --output|-o) output_path="$2"; shift 2 ;;
          *) url="$1"; shift ;;
        esac
      done

      if [[ -z "$url" ]]; then
        echo "Usage: get-image-from-video-url <URL> [--output <path>]" >&2
        return 1
      fi

      local ytdlp ffmpeg
      ytdlp=$(command -v yt-dlp) || { echo "yt-dlp not found" >&2; return 1; }
      ffmpeg=$(command -v ffmpeg) || { echo "ffmpeg not found" >&2; return 1; }

      local temp_base
      temp_base=$(mktemp -t frame_extract_XXXXXX)
      local temp_pattern="''${temp_base}.%(ext)s"

      "$ytdlp" --no-warnings --no-playlist -f best -o "$temp_pattern" "$url"
      if [[ $? -ne 0 ]]; then
        echo "yt-dlp failed." >&2
        rm -f "''${temp_base}".*
        return 1
      fi

      local video_file
      video_file=$(ls -1 "''${temp_base}".* 2>/dev/null | head -n1)
      if [[ -z "$video_file" ]]; then
        echo "yt-dlp did not produce a video file." >&2
        return 1
      fi

      if [[ -z "$output_path" ]]; then
        local safe_name
        safe_name=$(basename "$url" | sed 's/[^a-zA-Z0-9_-]/_/g')
        [[ -z "$safe_name" ]] && safe_name="frame"
        output_path="$(pwd)/''${safe_name}.png"
      fi

      "$ffmpeg" -i "$video_file" -vframes 1 -q:v 2 -y "$output_path"
      if [[ $? -ne 0 ]]; then
        echo "ffmpeg failed." >&2
        rm -f "$video_file"
        return 1
      fi

      rm -f "$video_file"
      echo "✅ Image saved to: $output_path"
    }

    # ------------------------------------------------------------------
    # Get-YtTranscript
    # ------------------------------------------------------------------
    function get-yt-transcript() {
      local url=""
      local cookies="./www.youtube.com_cookies.txt"
      local langs="en.*,en,en-US,en-GB"

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --url) url="$2"; shift 2 ;;
          --cookies) cookies="$2"; shift 2 ;;
          --langs) langs="$2"; shift 2 ;;
          *) url="$1"; shift ;;
        esac
      done

      if [[ -z "$url" ]]; then
        echo "Usage: get-yt-transcript <URL> [--cookies <path>] [--langs <langs>]" >&2
        return 1
      fi

      if [[ ! -f "$cookies" ]]; then
        echo "Cookie file not found: $cookies" >&2
        return 1
      fi

      local tmp_dir
      tmp_dir=$(mktemp -d -t yttranscript_XXXXXX)
      local out_tpl="$tmp_dir/%(id)s.%(ext)s"

      _invoke_dl() {
        local langs_arg="$1"
        local auto_flag="$2"
        local args=("--cookies" "$cookies" "--skip-download" "--sub-format" "vtt" "--sub-langs" "$langs_arg" "-o" "$out_tpl")
        if [[ "$auto_flag" == "auto" ]]; then
          args+=("--write-auto-subs")
        else
          args+=("--write-subs")
        fi
        args+=("--" "$url")
        yt-dlp "''${args[@]}" >/dev/null 2>&1
        find "$tmp_dir" -maxdepth 1 -name "*.vtt" -type f 2>/dev/null
      }

      local files
      files=$(_invoke_dl "$langs" "manual")
      [[ -z "$files" ]] && files=$(_invoke_dl "$langs" "auto")
      [[ -z "$files" ]] && files=$(_invoke_dl "all" "manual")
      [[ -z "$files" ]] && files=$(_invoke_dl "all" "auto")

      if [[ -z "$files" ]]; then
        echo "No subtitles available for $url" >&2
        rm -rf "$tmp_dir"
        return 1
      fi

      local chosen=""
      local IFS=','
      for pat in $langs; do
        # Removes the trailing .* (if any) to get the bare language code
        local bare="''${pat%.\*}"
        chosen=$(echo "$files" | grep -E "\.''${bare}(\.|$)" | head -n1)
        if [[ -n "$chosen" ]]; then
          break
        fi
      done
      unset IFS

      if [[ -z "$chosen" ]]; then
        chosen=$(echo "$files" | head -n1)
      fi

      # Parse VTT: Ignore headers/timestamps, strip HTML tags, trim whitespace, deduplicate, and join lines
      local text
      text=$(grep -vE '^\s*(WEBVTT|Kind:|Language:)|-->|^\s*$' "$chosen" | \
             sed 's/<[^>]*>//g' | \
             sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | \
             awk 'prev!=$0 {print; prev=$0}' | \
             tr '\n' ' ')
      
      if [[ -z "$text" ]]; then
        echo "Subtitle file $(basename "$chosen") was empty after cleanup." >&2
        rm -rf "$tmp_dir"
        return 1
      fi

      # Copy to clipboard using the appropriate utility
      if command -v wl-copy >/dev/null 2>&1; then
        echo -n "$text" | wl-copy
      elif command -v xclip >/dev/null 2>&1; then
        echo -n "$text" | xclip -selection clipboard
      elif command -v xsel >/dev/null 2>&1; then
        echo -n "$text" | xsel --clipboard --input
      else
        echo "No clipboard utility (wl-copy, xclip, xsel) found. Printing to stdout:" >&2
        echo "$text"
      fi

      echo "Copied ''${#text} chars from $(basename "$chosen") to clipboard." >&2
      rm -rf "$tmp_dir"
    }
  '';
}
