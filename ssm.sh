#!/usr/bin/env bash
# ssm: kết nối EC2 qua AWS Session Manager, dùng chung cho mọi instance (sso, illust, photo, ...).
#
# Cách dùng:
#   ssm [-p profile] [-r region] list [từ khóa]                # liệt kê instance đang chạy
#   ssm [-p profile] connect <tên|id> [-u user]                # mở shell (-u ec2-user: vào thẳng user đó)
#   ssm [-p profile] run <tên|id> [-a] -- <lệnh>               # chạy lệnh (bằng root), in kết quả
#                                                              #   -a: chạy trên MỌI instance khớp tên
#   ssm [-p profile] forward <tên|id> [host:]port [local_port] # port-forward về localhost
#   ssm [-p profile] web <tên|id> [domains] [rport] [lport]    # tự mở tunnel + /etc/hosts (tự dọn khi Ctrl+C)
#   ssm [-p profile] db [tên DB] [instance trung gian]         # tunnel tới DB, không cần bastion
#     Đọc DB_HOST_/DB_PORT_/LOCAL_PORT_/DB_USER_/DB_PASS_<TÊN> trong ~/.aws/aws-tools.env.
#     Đi qua một instance có SSM Online, cùng mạng với DB (VD: web server của chính dịch vụ đó).
#     Copy mật khẩu vào clipboard: mật khẩu tĩnh nếu có, không thì IAM token (hết hạn sau 15 phút).
#     Không truyền -p thì dùng profile prod.
#
# <tên>: tìm theo tag Name, không phân biệt hoa thường, khớp một phần ("illust" khớp "illust-prod-web-1").
#   Có instance trùng tên chính xác thì chỉ lấy nó; khớp nhiều instance thì hiện menu để chọn.
# profile: -p > $AWS_PROFILE > default. region: -r > $AWS_REGION > region của profile.
# run: output mỗi instance bị AWS cắt ở ~24000 ký tự.
#
# Ví dụ:
#   ssm -p prod list illust
#   ssm -p prod connect photo -u ec2-user
#   ssm -p prod run sso -- 'cd /path/to/sso-server && ./scripts/login-limit.sh list'
#   ssm -p prod forward sso my-redis.xxxx.cache.amazonaws.com:6379 16379
#   ssm db photo_read1 photoWebServer-arm

set -euo pipefail

usage() { awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit "${1:-1}"; }
die() { echo "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "Thiếu công cụ 'jq'. Cài đặt trên macOS: brew install jq"

PROFILE="${AWS_PROFILE:-default}"
PROFILE_GIVEN="${AWS_PROFILE:+1}"
REGION="${AWS_REGION:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    -p) PROFILE="${2:?Thiếu profile}"; PROFILE_GIVEN=1; shift 2 ;;
    -r) REGION="${2:?Thiếu region}"; shift 2 ;;
    -h|--help) usage 0 ;;
    *) break ;;
  esac
done

aws_() {
  if [ -n "$REGION" ]; then aws --profile "$PROFILE" --region "$REGION" "$@"
  else aws --profile "$PROFILE" "$@"; fi
}

# Mỗi dòng: id <TAB> name <TAB> private ip <TAB> trạng thái SSM (Online / ConnectionLost / no-ssm), sắp theo name
instances() {
  local ec2 ssm
  ec2="$(aws_ ec2 describe-instances --filters Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].[InstanceId, (Tags[?Key==`Name`].Value)[0] || `-`, PrivateIpAddress || `-`]' \
    --output text)" || die "Không gọi được EC2 API với profile '$PROFILE' (sai profile, hết hạn token/MFA?)."
  ssm="$(aws_ ssm describe-instance-information \
    --query 'InstanceInformationList[].[InstanceId,PingStatus]' --output text 2>/dev/null)" || ssm=""
  awk -F'\t' -v OFS='\t' 'NR==FNR{st[$1]=$2; next} $1!=""{print $1, $2, $3, ($1 in st ? st[$1] : "no-ssm")}' \
    <(printf '%s\n' "$ssm") <(printf '%s\n' "$ec2") | sort -t$'\t' -k2,2
}

# Lọc theo từ khóa (trong name hoặc id, không phân biệt hoa thường)
match() { awk -F'\t' -v k="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" \
  'k=="" || index(tolower($2), k) || index($1, k)'; }

print_table() { awk -F'\t' '{printf "  %2d) %-45s %-20s %-16s %s\n", NR, $2, $1, $3, $4}'; }

# In ra instance id (mỗi dòng một id). $2=1: lấy hết các instance khớp, không hỏi.
resolve() {
  local kw="$1" all="${2:-0}" rows exact n pick
  case "$kw" in i-*) echo "$kw"; return ;; esac
  rows="$(instances | match "$kw")"
  [ -n "$rows" ] || die "Không có instance đang chạy nào khớp '$kw' (profile $PROFILE). Thử: ssm -p $PROFILE list"
  exact="$(printf '%s\n' "$rows" | awk -F'\t' -v k="$kw" 'tolower($2)==tolower(k)')"
  [ -n "$exact" ] && rows="$exact"
  n="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
  if [ "$n" -eq 1 ] || [ "$all" = 1 ]; then
    printf '%s\n' "$rows" | awk -F'\t' '{printf "→ %s (%s, %s)\n", $2, $1, $4}' >&2
    printf '%s\n' "$rows" | cut -f1
    return
  fi
  echo "Có $n instance khớp '$kw':" >&2
  printf '%s\n' "$rows" | print_table >&2
  read -r -p "Chọn (1-$n): " pick </dev/tty
  case "$pick" in ''|*[!0-9]*) die "Lựa chọn không hợp lệ" ;; esac
  { [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ]; } || die "Lựa chọn không hợp lệ"
  printf '%s\n' "$rows" | sed -n "${pick}p" | cut -f1
}

cmd_list() {
  local rows
  rows="$(instances | match "${1:-}")"
  [ -n "$rows" ] || { echo "(không có instance nào)"; return; }
  printf '%s\n' "$rows" | print_table
}

cmd_connect() {
  local kw="${1:?Thiếu tên hoặc id instance}" user="" id
  shift
  if [ "${1:-}" = "-u" ]; then
    user="${2:?Thiếu user}"
    case "$user" in *[!a-zA-Z0-9_.-]*) die "User không hợp lệ: $user" ;; esac
  fi
  id="$(resolve "$kw")"
  if [ -n "$user" ]; then
    # Dùng session mặc định + auto sudo su qua PTY (không cần quyền AWS-StartInteractiveCommand)
    python3 -c '
import pty, os, sys, select, signal, fcntl, termios, tty

target, profile, region, switch_user = sys.argv[1:5]
cmd = ["aws", "--profile", profile]
if region:
    cmd += ["--region", region]
cmd += ["ssm", "start-session", "--target", target]

def sync_win_size(fd):
    try:
        size = fcntl.ioctl(sys.stdin.fileno(), termios.TIOCGWINSZ, b"\0" * 8)
        fcntl.ioctl(fd, termios.TIOCSWINSZ, size)
    except Exception:
        pass

pid, fd = pty.fork()
if pid == 0:
    os.execvp("aws", cmd)

sync_win_size(fd)
signal.signal(signal.SIGWINCH, lambda signum, frame: sync_win_size(fd))

switched = False
suppress_until_login = False
sw_cmd = f"sudo su - {switch_user}".encode()
old_settings = termios.tcgetattr(sys.stdin)
tty.setraw(sys.stdin)

try:
    while True:
        r, _, _ = select.select([sys.stdin, fd], [], [])
        if sys.stdin in r:
            data = os.read(sys.stdin.fileno(), 1024)
            if not data:
                break
            os.write(fd, data)
        if fd in r:
            data = os.read(fd, 1024)
            if not data:
                break
            if not switched and (b"sh-4.2$" in data or b"sh-5.2$" in data or b"$ " in data):
                os.write(fd, sw_cmd + b"\n")
                switched = True
                suppress_until_login = True
                continue
            if suppress_until_login:
                if b"Last login" in data or (switch_user.encode() + b"@") in data:
                    idx = data.find(b"Last login")
                    if idx == -1:
                        idx = data.find(switch_user.encode() + b"@")
                    os.write(sys.stdout.fileno(), data[idx:])
                    sys.stdout.flush()
                    suppress_until_login = False
            else:
                os.write(sys.stdout.fileno(), data)
                sys.stdout.flush()
finally:
    termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
' "$id" "$PROFILE" "$REGION" "$user"
  else
    aws_ ssm start-session --target "$id"
  fi
}

cmd_run() {
  local kw="${1:?Thiếu tên hoặc id instance}" all=0 ids cmd_id id inv status rc=0
  shift
  [ "${1:-}" = "-a" ] && { all=1; shift; }
  [ "${1:-}" = "--" ] && shift
  [ $# -gt 0 ] || die "Thiếu lệnh. Ví dụ: ssm run $kw -- 'uptime'"
  ids="$(resolve "$kw" "$all")"
  # shellcheck disable=SC2086  # ids: mỗi id một từ
  cmd_id="$(aws_ ssm send-command --document-name AWS-RunShellScript --instance-ids $ids \
    --parameters "$(jq -nc --arg c "$*" '{commands: [$c]}')" \
    --query Command.CommandId --output text)"
  for id in $ids; do
    while :; do
      inv="$(aws_ ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" --output json 2>/dev/null)" || inv=""
      status="$(printf '%s' "$inv" | jq -r '.Status // "Pending"' 2>/dev/null || echo Pending)"
      case "$status" in Pending|InProgress|Delayed) sleep 2 ;; *) break ;; esac
    done
    echo "===== $id: $status (exit $(printf '%s' "$inv" | jq -r '.ResponseCode')) =====" >&2
    printf '%s' "$inv" | jq -r '.StandardOutputContent'
    printf '%s' "$inv" | jq -r '.StandardErrorContent | select(. != "")' >&2
    [ "$status" = "Success" ] || rc=1
  done
  return "$rc"
}

cmd_forward() {
  local kw="${1:?Thiếu tên hoặc id instance}" spec="${2:?Thiếu [host:]port}" lport="${3:-}" host="" port id
  case "$spec" in *:*) host="${spec%:*}"; port="${spec##*:}" ;; *) host="127.0.0.1"; port="$spec" ;; esac
  lport="${lport:-$port}"
  id="$(resolve "$kw")"
  echo "localhost:$lport ⇒ ${host}:$port qua $id (Ctrl+C để dừng)" >&2
  # Luôn dùng AWS-StartPortForwardingSessionToRemoteHost (mặc định host=127.0.0.1) để tránh bị IAM chặn AWS-StartPortForwardingSession
  aws_ ssm start-session --target "$id" --document-name AWS-StartPortForwardingSessionToRemoteHost \
    --parameters "$(jq -nc --arg h "$host" --arg p "$port" --arg l "$lport" \
      '{host: [$h], portNumber: [$p], localPortNumber: [$l]}')"
}

cmd_web() {
  local hist_file="$HOME/.aws/ssm-web-history.json"
  local quick=0
  if [ "${1:-}" = "-q" ] || [ "${1:-}" = "--quick" ]; then
    quick=1
    shift
  fi
  local kw="${1:-}" domains_raw="${2:-}" rport="${3:-}" lport="${4:-}"
  local id="" marker scheme hosts_line d clean_domains=""

  # Nếu không truyền tham số và có lịch sử gần nhất → -q mở thẳng luôn, không hỏi
  if [ -z "$kw" ] && [ -f "$hist_file" ]; then
    local last_id last_domains last_rport last_lport again=""
    last_id="$(jq -r '.last.id // empty' "$hist_file" 2>/dev/null || true)"
    last_domains="$(jq -r '.last.domains // empty' "$hist_file" 2>/dev/null || true)"
    last_rport="$(jq -r '.last.rport // "80"' "$hist_file" 2>/dev/null || true)"
    last_lport="$(jq -r '.last.lport // "8080"' "$hist_file" 2>/dev/null || true)"
    if [ -n "$last_id" ] && [ -n "$last_domains" ]; then
      if [ "$quick" = "1" ]; then
        echo "⚡ Mở nhanh: $last_domains ($last_id, port $last_rport → $last_lport)" >&2
        id="$last_id"
        domains_raw="$last_domains"
        rport="$last_rport"
        lport="$last_lport"
      else
        echo "Lần gần nhất: $last_domains ($last_id, port $last_rport → $last_lport)" >&2
        read -r -p "Enter = mở lại ngay, 'n' = chọn server/domain khác: " again </dev/tty
        if [ -z "$again" ]; then
          id="$last_id"
          domains_raw="$last_domains"
          rport="$last_rport"
          lport="$last_lport"
        fi
      fi
    elif [ "$quick" = "1" ]; then
      echo "Chưa có lịch sử kết nối web. Chuyển sang cấu hình lần đầu..." >&2
      quick=0
    fi
  elif [ "$quick" = "1" ] && [ -z "$kw" ]; then
    echo "Chưa có lịch sử kết nối web. Chuyển sang cấu hình lần đầu..." >&2
    quick=0
  fi

  rport="${rport:-80}"
  lport="${lport:-8080}"

  if [ -z "$id" ]; then
    [ -n "$kw" ] || read -r -p "Tên EC2 (VD: illust, photo; Enter = tất cả): " kw </dev/tty
    id="$(resolve "$kw")"
  fi

  if [ -z "$domains_raw" ]; then
    local saved="" saved_count=0 pick_raw item found=""
    if [ -f "$hist_file" ]; then
      saved="$(jq -r --arg id "$id" '(.instances[$id] // [])[]' "$hist_file" 2>/dev/null | awk 'NF' | sort -u || true)"
    fi
    if [ -n "$saved" ]; then
      saved_count="$(printf '%s\n' "$saved" | wc -l | tr -d ' ')"
      echo "Domain đã dùng trên $id:" >&2
      printf '%s\n' "$saved" | awk '{printf "  %2d) %s\n", NR, $0}' >&2
      echo "   a) Chọn tất cả   r) Quét Route 53" >&2
      read -r -p "Chọn (VD: 1, 1,2, a, r, hoặc nhập domain mới): " pick_raw </dev/tty
      if [ "$pick_raw" = "a" ] || [ "$pick_raw" = "A" ]; then
        domains_raw="$(printf '%s\n' "$saved" | tr '\n' ' ')"
      elif [ "$pick_raw" != "r" ] && [ "$pick_raw" != "R" ]; then
        for item in $(printf '%s' "$pick_raw" | tr ',' ' '); do
          case "$item" in
            ''|*[!0-9]*)
              domains_raw="${domains_raw:+$domains_raw }$item"
              ;;
            *)
              if [ "$item" -ge 1 ] && [ "$item" -le "$saved_count" ]; then
                d="$(printf '%s\n' "$saved" | sed -n "${item}p")"
                domains_raw="${domains_raw:+$domains_raw }$d"
              else
                die "Số lựa chọn không hợp lệ: $item"
              fi
              ;;
          esac
        done
      fi
    fi
  fi

  # Chỉ quét Route 53 khi chưa có domain và người dùng chọn 'r' hoặc chưa có lịch sử
  if [ -z "$domains_raw" ]; then
    local do_r53="y"
    if [ ! -f "$hist_file" ] || [ "$(jq -r --arg id "$id" '(.instances[$id] // []) | length' "$hist_file" 2>/dev/null || echo 0)" -eq 0 ]; then
      read -r -p "Domain test (cách nhau dấu cách/phẩy, hoặc 'r' để quét Route 53): " domains_raw </dev/tty
      if [ "$domains_raw" = "r" ] || [ "$domains_raw" = "R" ]; then
        domains_raw=""
      else
        do_r53="n"
      fi
    fi

    if [ -z "$domains_raw" ] && [ "$do_r53" = "y" ]; then
      local r53_profile="${R53_PROFILE:-default}" ips pub_ip priv_ip found="" pick_raw item
      local zones_raw zone_count filtered_zones z_filter="" z_id z_name z_idx=0
      ips="$(aws_ ec2 describe-instances --instance-ids "$id" \
        --query 'Reservations[0].Instances[0].[PublicIpAddress || `-`, PrivateIpAddress || `-`]' \
        --output text 2>/dev/null || true)"
      pub_ip="$(printf '%s' "$ips" | awk '{print $1}')"
      priv_ip="$(printf '%s' "$ips" | awk '{print $2}')"
      [ "$pub_ip" = "-" ] && pub_ip=""
      [ "$priv_ip" = "-" ] && priv_ip=""

      if [ -n "$pub_ip" ] || [ -n "$priv_ip" ]; then
        echo "Đang lấy danh sách Hosted Zone Route 53 (profile '$r53_profile') cho IP ${pub_ip:-?}${priv_ip:+ / $priv_ip}..." >&2
        zones_raw="$(aws --profile "$r53_profile" route53 list-hosted-zones \
          --query 'HostedZones[].[Id,Name]' --output text 2>/dev/null || true)"
        zone_count="$(printf '%s\n' "$zones_raw" | awk 'NF' | wc -l | tr -d ' ')"

        if [ "$zone_count" -gt 5 ]; then
          echo "Có $zone_count Hosted Zone trên Route 53." >&2
          read -r -p "Lọc zone theo từ khóa (VD: illust, photo; Enter = quét tất cả, '-' = bỏ qua): " z_filter </dev/tty
        fi

        if [ "$z_filter" != "-" ] && [ -n "$zones_raw" ]; then
          filtered_zones="$(printf '%s\n' "$zones_raw" | awk -F'\t' -v k="$(printf '%s' "$z_filter" | tr '[:upper:]' '[:lower:]')" '
            NF >= 2 && (k == "" || index(tolower($2), k)) { print $1 "\t" $2 }
          ')"
          local scan_total
          scan_total="$(printf '%s\n' "$filtered_zones" | awk 'NF' | wc -l | tr -d ' ')"
          if [ "$scan_total" -gt 0 ]; then
            while IFS=$'\t' read -r z_id z_name; do
              [ -n "$z_id" ] || continue
              z_idx=$((z_idx + 1))
              printf '\r  [%d/%d] Đang quét %-40s' "$z_idx" "$scan_total" "${z_name%.}" >&2
              found+="$(aws --profile "$r53_profile" route53 list-resource-record-sets \
                --hosted-zone-id "$z_id" --output json 2>/dev/null \
                | jq -r --arg pub "$pub_ip" --arg priv "$priv_ip" '
                  .ResourceRecordSets[]
                  | select(.Type == "A" and .ResourceRecords != null)
                  | select(any(.ResourceRecords[]; ($pub != "" and .Value == $pub) or ($priv != "" and .Value == $priv)))
                  | .Name | sub("\\.$"; "")
                ' 2>/dev/null || true)"$'\n'
            done <<< "$filtered_zones"
            echo "" >&2
          fi
        fi
        found="$(printf '%s' "$found" | awk 'NF' | sort -u)"
      fi

      if [ -n "$found" ]; then
        local total
        total="$(printf '%s\n' "$found" | wc -l | tr -d ' ')"
        echo "Tìm thấy $total domain Route 53 trỏ vào $id:" >&2
        printf '%s\n' "$found" | awk '{printf "  %2d) %s\n", NR, $0}' >&2
        echo "   a) Chọn tất cả" >&2
        read -r -p "Chọn (VD: 1, 1,3, a, hoặc nhập domain khác): " pick_raw </dev/tty
        if [ "$pick_raw" = "a" ] || [ "$pick_raw" = "A" ]; then
          domains_raw="$(printf '%s\n' "$found" | tr '\n' ' ')"
        else
          for item in $(printf '%s' "$pick_raw" | tr ',' ' '); do
            case "$item" in
              ''|*[!0-9]*)
                domains_raw="${domains_raw:+$domains_raw }$item"
                ;;
              *)
                if [ "$item" -ge 1 ] && [ "$item" -le "$total" ]; then
                  d="$(printf '%s\n' "$found" | sed -n "${item}p")"
                  domains_raw="${domains_raw:+$domains_raw }$d"
                else
                  die "Số lựa chọn không hợp lệ: $item"
                fi
                ;;
            esac
          done
        fi
      else
        echo "Không tìm thấy A record Route 53 nào khớp IP của $id." >&2
        read -r -p "Domain test (cách nhau dấu cách/phẩy): " domains_raw </dev/tty
      fi
    fi
  fi

  for d in $(printf '%s' "$domains_raw" | tr ',' ' '); do
    case "$d" in
      ''|*[!a-zA-Z0-9.-]*) die "Domain không hợp lệ: $d" ;;
    esac
    clean_domains="${clean_domains:+$clean_domains }$d"
  done
  [ -n "$clean_domains" ] || die "Chưa nhập domain nào."

  case "$rport" in ''|*[!0-9]*) die "Remote port không hợp lệ: $rport" ;; esac
  case "$lport" in ''|*[!0-9]*) die "Local port không hợp lệ: $lport" ;; esac

  # Lưu lịch sử để lần sau chỉ cần Enter mở lại ngay
  mkdir -p "$(dirname "$hist_file")"
  local domains_json tmp_hist
  domains_json="$(printf '%s\n' $clean_domains | jq -R . | jq -s .)"
  tmp_hist="$(mktemp)"
  ( [ -f "$hist_file" ] && cat "$hist_file" || echo '{}' ) \
    | jq --arg id "$id" --arg domains "$clean_domains" --arg rport "$rport" --arg lport "$lport" --argjson dlist "$domains_json" '
      .last = {id: $id, domains: $domains, rport: $rport, lport: $lport}
      | .instances[$id] = (((.instances[$id] // []) + $dlist) | unique)
    ' > "$tmp_hist" && mv "$tmp_hist" "$hist_file" || rm -f "$tmp_hist"

  scheme="https"
  [ "$rport" = "80" ] && scheme="http"

  # Đọc cấu hình SSO mặc định từ ~/.aws/aws-tools.env (không hardcode domain nội bộ trong repo public)
  local env_file="$HOME/.aws/aws-tools.env"
  local cfg_sso_domain="" cfg_sso_kw="sso" cfg_sso_rport="80" cfg_sso_lport="8081"
  if [ -f "$env_file" ]; then
    set +u
    # shellcheck disable=SC1090
    . "$env_file"
    cfg_sso_domain="${SSO_DOMAIN:-}"
    cfg_sso_kw="${SSO_EC2_KEYWORD:-sso}"
    cfg_sso_rport="${SSO_REMOTE_PORT:-80}"
    cfg_sso_lport="${SSO_LOCAL_PORT:-8081}"
    set -u
  fi

  # Tự động tìm 1 instance SSO Online đầu tiên khi cần (không bắt user cấu hình 5 câu)
  local sso_id="" sso_domain="" sso_rport="" sso_lport="" sso_ans="" sso_pid="" sso_marker=""
  if [ -t 0 ]; then
    local saved_sso_id saved_sso_domain saved_sso_rport saved_sso_lport
    saved_sso_id="$(jq -r '.sso.id // empty' "$hist_file" 2>/dev/null || true)"
    saved_sso_domain="$(jq -r --arg d "$cfg_sso_domain" '.sso.domain // $d' "$hist_file" 2>/dev/null || true)"
    saved_sso_rport="$(jq -r --arg p "$cfg_sso_rport" '.sso.rport // $p' "$hist_file" 2>/dev/null || true)"
    saved_sso_lport="$(jq -r --arg p "$cfg_sso_lport" '.sso.lport // $p' "$hist_file" 2>/dev/null || true)"

    if [ -n "$saved_sso_id" ] && [ -n "$saved_sso_domain" ]; then
      if [ "$quick" = "1" ]; then
        sso_id="$saved_sso_id"
        sso_domain="$saved_sso_domain"
        sso_rport="$saved_sso_rport"
        sso_lport="$saved_sso_lport"
      else
        read -r -p "Mở kèm SSO ($saved_sso_domain)? [Y/n]: " sso_ans </dev/tty
        case "$sso_ans" in
          n|N) ;;
          *)
            sso_id="$saved_sso_id"
            sso_domain="$saved_sso_domain"
            sso_rport="$saved_sso_rport"
            sso_lport="$saved_sso_lport"
            ;;
        esac
      fi
    elif [ "$quick" != "1" ] && [ -n "$cfg_sso_domain" ]; then
      # Lần đầu: đọc SSO_DOMAIN từ ~/.aws/aws-tools.env và tự dò EC2 khớp từ khóa theo ranh giới từ (tránh khớp nhầm "cssoft")
      local auto_sso_id
      auto_sso_id="$(instances 2>/dev/null | awk -F'\t' -v k="$(printf '%s' "$cfg_sso_kw" | tr '[:upper:]' '[:lower:]')" 'tolower($2) ~ "(^|[-_])" k "([-_]|$)" && $4=="Online" {print $1; exit}' || true)"
      if [ -n "$auto_sso_id" ]; then
        read -r -p "Mở kèm SSO ($cfg_sso_domain → $auto_sso_id, ${cfg_sso_rport}→${cfg_sso_lport})? [Y/n]: " sso_ans </dev/tty
        case "$sso_ans" in
          n|N) ;;
          *)
            sso_id="$auto_sso_id"
            sso_domain="$cfg_sso_domain"
            sso_rport="$cfg_sso_rport"
            sso_lport="$cfg_sso_lport"
            tmp_hist="$(mktemp)"
            ( [ -f "$hist_file" ] && cat "$hist_file" || echo '{}' ) \
              | jq --arg sid "$sso_id" --arg sd "$sso_domain" --arg sr "$sso_rport" --arg sl "$sso_lport" '
                .sso = {id: $sid, domain: $sd, rport: $sr, lport: $sl}
              ' > "$tmp_hist" && mv "$tmp_hist" "$hist_file" || rm -f "$tmp_hist"
            ;;
        esac
      fi
    fi
  fi

  marker="# aws-tools-ssm:${id}"
  hosts_line="127.0.0.1 ${clean_domains} ${marker}"

  echo "Cập nhật /etc/hosts (cần mật khẩu máy Mac nếu được hỏi)..." >&2
  sudo sed -i '' "/# aws-tools-ssm:${id}\$/d" /etc/hosts
  printf '%s\n' "$hosts_line" | sudo tee -a /etc/hosts >/dev/null

  if [ -n "$sso_id" ] && [ -n "$sso_domain" ]; then
    sso_marker="# aws-tools-ssm-sso:${sso_id}"
    sudo sed -i '' "/# aws-tools-ssm-sso:${sso_id}\$/d" /etc/hosts
    printf '127.0.0.1 %s %s\n' "$sso_domain" "$sso_marker" | sudo tee -a /etc/hosts >/dev/null
  fi

  cleanup_hosts() {
    local c_id="${1:-}" c_sso_id="${2:-}" c_sso_pid="${3:-}" c_sso_marker="${4:-}" c_proxy_pid="${5:-}" c_cert_dir="${6:-}"
    echo "" >&2
    if [ -n "$c_proxy_pid" ]; then
      sudo kill "$c_proxy_pid" 2>/dev/null || true
    fi
    if [ -n "$c_sso_pid" ]; then
      kill "$c_sso_pid" 2>/dev/null || true
    fi
    if [ -n "$c_cert_dir" ]; then
      rm -rf "$c_cert_dir" 2>/dev/null || true
    fi
    echo "Đang dọn /etc/hosts..." >&2
    if [ -n "$c_id" ]; then
      sudo sed -i '' "/# aws-tools-ssm:${c_id}\$/d" /etc/hosts 2>/dev/null || true
    fi
    if [ -n "$c_sso_marker" ] && [ -n "$c_sso_id" ]; then
      sudo sed -i '' "/# aws-tools-ssm-sso:${c_sso_id}\$/d" /etc/hosts 2>/dev/null || true
    fi
    echo "Đã dọn xong /etc/hosts." >&2
  }
  trap "cleanup_hosts '$id' '${sso_id:-}' '' '${sso_marker:-}' '' ''" EXIT INT TERM

  # Dùng Private IP của chính EC2 thay cho 127.0.0.1 (tránh lỗi "Forwarding to IP address 127.0.0.1 is forbidden")
  local target_host="127.0.0.1" sso_target_host="127.0.0.1" proxy_pid="" cert_dir=""
  target_host="$(aws_ ec2 describe-instances --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text 2>/dev/null || true)"
  [ -n "$target_host" ] && [ "$target_host" != "None" ] || target_host="127.0.0.1"

  if [ -n "$sso_id" ] && [ -n "$sso_domain" ]; then
    sso_target_host="$(aws_ ec2 describe-instances --instance-ids "$sso_id" \
      --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text 2>/dev/null || true)"
    [ -n "$sso_target_host" ] && [ "$sso_target_host" != "None" ] || sso_target_host="127.0.0.1"
    echo "Đang mở tunnel SSO nền (${sso_id}: ${sso_target_host}:${sso_rport} → localhost:${sso_lport})..." >&2
    aws_ ssm start-session --target "$sso_id" --document-name AWS-StartPortForwardingSessionToRemoteHost \
      --parameters "$(jq -nc --arg h "$sso_target_host" --arg p "$sso_rport" --arg l "$sso_lport" \
        '{host: [$h], portNumber: [$p], localPortNumber: [$l]}')" >/tmp/aws-tools-ssm-sso.log 2>&1 &
    sso_pid=$!
    trap "cleanup_hosts '$id' '$sso_id' '$sso_pid' '$sso_marker' '' ''" EXIT INT TERM
  fi

  # Mở reverse proxy nhẹ trên 127.0.0.1:80 (HTTP) + 127.0.0.1:443 (HTTPS self-signed tạm, không đụng Keychain)
  local use_port80=0 use_port443=0
  if [ "$rport" = "80" ] && ! lsof -nP -iTCP:80 -sTCP:LISTEN >/dev/null 2>&1; then
    local cert_file="" key_file="" san_list="" cn_domain=""
    if command -v openssl >/dev/null 2>&1 && ! lsof -nP -iTCP:443 -sTCP:LISTEN >/dev/null 2>&1; then
      cert_dir="$(mktemp -d)"
      chmod 700 "$cert_dir"
      for d in $clean_domains ${sso_domain:-}; do
        [ -n "$d" ] || continue
        [ -n "$cn_domain" ] || cn_domain="$d"
        san_list="${san_list:+$san_list,}DNS:${d}"
      done
      if [ -n "$san_list" ] && openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
        -keyout "$cert_dir/key.pem" -out "$cert_dir/cert.pem" \
        -subj "/CN=${cn_domain}" -addext "subjectAltName=${san_list}" >/dev/null 2>&1; then
        chmod 600 "$cert_dir/key.pem"
        cert_file="$cert_dir/cert.pem"
        key_file="$cert_dir/key.pem"
        use_port443=1
      fi
    fi

    sudo python3 -c '
import http.client, http.server, ssl, sys, threading

web_port = int(sys.argv[1])
sso_port = int(sys.argv[2]) if sys.argv[2] else 0
sso_host = sys.argv[3].lower() if len(sys.argv) > 3 else ""
cert_file = sys.argv[4] if len(sys.argv) > 4 else ""
key_file = sys.argv[5] if len(sys.argv) > 5 else ""
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding", "upgrade"}

def make_handler(proto):
    class Proxy(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def log_message(self, fmt, *args):
            pass
        def _forward(self):
            host_hdr = self.headers.get("Host", "")
            host_only = host_hdr.split(":")[0].lower()
            port = sso_port if (sso_port and sso_host and host_only == sso_host) else web_port
            length = int(self.headers.get("Content-Length", "0") or "0")
            body = self.rfile.read(length) if length > 0 else None
            headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
            headers["X-Forwarded-Proto"] = proto
            headers["Connection"] = "close"
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
            try:
                conn.request(self.command, self.path, body=body, headers=headers)
                resp = conn.getresponse()
                data = resp.read()
                self.send_response(resp.status, resp.reason)
                for k, v in resp.getheaders():
                    if k.lower() not in HOP and k.lower() != "content-length":
                        self.send_header(k, v)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Connection", "close")
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass
            except Exception as e:
                msg = f"Proxy error: {e}\n".encode()
                self.send_response(502)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(msg)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(msg)
            finally:
                conn.close()
        do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = _forward
    return Proxy

http_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 80), make_handler("http"))
threads = [threading.Thread(target=http_srv.serve_forever, daemon=True)]
if cert_file and key_file:
    https_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 443), make_handler("https"))
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
    https_srv.socket = ctx.wrap_socket(https_srv.socket, server_side=True)
    threads.append(threading.Thread(target=https_srv.serve_forever, daemon=True))
for t in threads:
    t.start()
for t in threads:
    t.join()
' "$lport" "${sso_lport:-0}" "${sso_domain:-}" "$cert_file" "$key_file" >/tmp/aws-tools-ssm-proxy.log 2>&1 &
    proxy_pid=$!
    use_port80=1
    trap "cleanup_hosts '$id' '${sso_id:-}' '${sso_pid:-}' '${sso_marker:-}' '$proxy_pid' '$cert_dir'" EXIT INT TERM
  fi

  echo "" >&2
  echo "Mở trình duyệt tại:" >&2
  if [ "$use_port80" = "1" ]; then
    local disp_scheme="http"
    [ "$use_port443" = "1" ] && disp_scheme="https"
    for d in $clean_domains; do
      echo "  ${disp_scheme}://${d}  (hỗ trợ cả http://)" >&2
    done
    if [ -n "$sso_id" ] && [ -n "$sso_domain" ]; then
      echo "  ${disp_scheme}://${sso_domain} (SSO)" >&2
    fi
    if [ "$use_port443" = "1" ]; then
      echo "  (HTTPS dùng chứng chỉ self-signed tạm — lần đầu Chrome cảnh báo chỉ cần bấm Advanced → Proceed)" >&2
    fi
  else
    for d in $clean_domains; do
      echo "  ${scheme}://${d}:${lport}" >&2
    done
    if [ -n "$sso_id" ] && [ -n "$sso_domain" ]; then
      local sso_scheme="https"
      [ "$sso_rport" = "80" ] && sso_scheme="http"
      echo "  ${sso_scheme}://${sso_domain}:${sso_lport} (SSO)" >&2
    fi
  fi
  echo "Giữ terminal này mở. Bấm Ctrl+C để đóng tunnel & tự động dọn /etc/hosts." >&2
  echo "" >&2

  aws_ ssm start-session --target "$id" --document-name AWS-StartPortForwardingSessionToRemoteHost \
    --parameters "$(jq -nc --arg h "$target_host" --arg p "$rport" --arg l "$lport" \
      '{host: [$h], portNumber: [$p], localPortNumber: [$l]}')"
}

cmd_db() {
  local env_file="$HOME/.aws/aws-tools.env" keys key n pick via
  local host port lport user pass token id
  [ -f "$env_file" ] || die "Không tìm thấy $env_file (file cấu hình của aws-tools)."
  [ -n "$PROFILE_GIVEN" ] || PROFILE=prod
  set +u
  # shellcheck disable=SC1090
  . "$env_file"
  set -u
  keys="$(set | awk -F= '/^DB_HOST_[A-Z0-9_]+=/{sub(/^DB_HOST_/, "", $1); print $1}' | sort -u)"
  [ -n "$keys" ] || die "Chưa có DB nào (DB_HOST_<TÊN>) trong $env_file."

  key="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]')"
  if [ -z "$key" ]; then
    n="$(printf '%s\n' "$keys" | wc -l | tr -d ' ')"
    echo "Chọn DB:" >&2
    printf '%s\n' "$keys" | while read -r k; do
      eval "printf '%s\t%s\n' \"\$k\" \"\${LOCAL_PORT_$k:-3306}\""
    done | awk -F'\t' '{printf "  %2d) %-20s (localhost:%s)\n", NR, tolower($1), $2}' >&2
    read -r -p "Chọn (1-$n): " pick </dev/tty
    case "$pick" in ''|*[!0-9]*) die "Lựa chọn không hợp lệ" ;; esac
    { [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ]; } || die "Lựa chọn không hợp lệ"
    key="$(printf '%s\n' "$keys" | sed -n "${pick}p")"
  fi
  case "$key" in *[!A-Z0-9_]*) die "Tên DB không hợp lệ: $1" ;; esac
  printf '%s\n' "$keys" | grep -qx "$key" || die "Không có DB_HOST_$key trong $env_file. Có: $(printf '%s ' $keys | tr '[:upper:]' '[:lower:]')"

  eval "host=\"\${DB_HOST_$key:-}\" port=\"\${DB_PORT_$key:-3306}\" lport=\"\${LOCAL_PORT_$key:-3306}\""
  eval "user=\"\${DB_USER_$key:-}\" pass=\"\${DB_PASS_$key:-}\""
  # Host used to sign the IAM token; must be a real RDS endpoint (a CNAME is rejected). Defaults to DB_HOST.
  eval "token_host=\"\${DB_TOKEN_HOST_$key:-\$host}\""

  if lsof -nP -iTCP:"$lport" -sTCP:LISTEN >/dev/null 2>&1; then
    die "Cổng localhost:$lport đang bị chiếm (tunnel cũ?). Tắt nó trước: lsof -nP -iTCP:$lport -sTCP:LISTEN"
  fi

  via="${2:-}"
  if [ -z "$via" ]; then
    via="$(printf '%s' "$key" | cut -d_ -f1 | tr '[:upper:]' '[:lower:]')"
    read -r -p "Instance trung gian (một phần tên, Enter = '$via'): " pick </dev/tty
    [ -n "$pick" ] && via="$pick"
  fi
  id="$(resolve "$via")"

  if [ -n "$pass" ]; then
    token="$pass"
    echo "Mật khẩu: tĩnh (từ aws-tools.env)" >&2
  else
    user="$(aws --profile base sts get-caller-identity --query Arn --output text | awk -F/ '{print $NF}')" \
      || die "Không lấy được IAM user (profile base). Chạy aws-login trước."
    token="$(aws --profile base rds generate-db-auth-token --hostname "$token_host" --port "$port" \
      --region ap-northeast-1 --username "$user")" || die "Không sinh được IAM token."
    echo "Mật khẩu: IAM token, hết hạn sau 15 phút (chạy lại lệnh này để lấy token mới)" >&2
  fi
  printf '%s' "$token" | pbcopy
  cat >&2 <<EOF
Đã copy mật khẩu vào clipboard. Trong DBeaver:
  Host: 127.0.0.1   Port: $lport   User: ${user:-(user DB của bạn)}   Mật khẩu: dán từ clipboard (Cmd+V)
  $( [ -z "$pass" ] && echo "SSL: bật Use SSL, CA = $HOME/aws-tools-db/global-bundle.pem" )
EOF
  echo "localhost:$lport ⇒ $host:$port qua $id. Giữ terminal này mở, Ctrl+C để đóng tunnel." >&2
  aws_ ssm start-session --target "$id" --document-name AWS-StartPortForwardingSessionToRemoteHost \
    --parameters "$(jq -nc --arg h "$host" --arg p "$port" --arg l "$lport" \
      '{host: [$h], portNumber: [$p], localPortNumber: [$l]}')"
}

CMD="${1:-}"
[ -n "$CMD" ] || usage
shift
case "$CMD" in
  list|ls) cmd_list "$@" ;;
  connect|c|ssh) cmd_connect "$@" ;;
  run|exec) cmd_run "$@" ;;
  forward|pf) cmd_forward "$@" ;;
  web) cmd_web "$@" ;;
  db) cmd_db "$@" ;;
  help) usage 0 ;;
  *) usage ;;
esac
