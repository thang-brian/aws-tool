#!/usr/bin/env bash
# ssm: kết nối EC2 qua AWS Session Manager, dùng chung cho mọi instance (sso, illust, photo, ...).
#
# Cách dùng:
#   ssm [-p profile] [-r region] list [từ khóa]                # liệt kê instance đang chạy
#   ssm [-p profile] connect <tên|id> [-u user]                # mở shell (-u ec2-user: vào thẳng user đó)
#   ssm [-p profile] run <tên|id> [-a] -- <lệnh>               # chạy lệnh (bằng root), in kết quả
#                                                              #   -a: chạy trên MỌI instance khớp tên
#   ssm [-p profile] forward <tên|id> [host:]port [local_port] # port-forward về localhost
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
    aws_ ssm start-session --target "$id" --document-name AWS-StartInteractiveCommand \
      --parameters "$(jq -nc --arg c "sudo su - $user" '{command: [$c]}')"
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
  case "$spec" in *:*) host="${spec%:*}"; port="${spec##*:}" ;; *) port="$spec" ;; esac
  lport="${lport:-$port}"
  id="$(resolve "$kw")"
  echo "localhost:$lport ⇒ ${host:-$id}:$port (Ctrl+C để dừng)" >&2
  if [ -n "$host" ]; then
    aws_ ssm start-session --target "$id" --document-name AWS-StartPortForwardingSessionToRemoteHost \
      --parameters "$(jq -nc --arg h "$host" --arg p "$port" --arg l "$lport" \
        '{host: [$h], portNumber: [$p], localPortNumber: [$l]}')"
  else
    aws_ ssm start-session --target "$id" --document-name AWS-StartPortForwardingSession \
      --parameters "$(jq -nc --arg p "$port" --arg l "$lport" '{portNumber: [$p], localPortNumber: [$l]}')"
  fi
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
  Host: 127.0.0.1   Port: $lport   User: ${user:-(user DB của bạn)}   Password: Cmd+V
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
  db) cmd_db "$@" ;;
  help) usage 0 ;;
  *) usage ;;
esac
