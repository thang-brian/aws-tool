#!/bin/bash
VERSION="2.16.1"
REPO_RAW_URL="https://raw.githubusercontent.com/thang-brian/aws-tool/refs/heads/master"

if [ -f "$HOME/.aws/aws-tools.env" ]; then
    source "$HOME/.aws/aws-tools.env"
fi

# ==========================================
# 0. CROSS-PLATFORM UTILITIES
# ==========================================
copy_to_clipboard() {
    if command -v pbcopy &> /dev/null; then
        pbcopy
    elif command -v clip.exe &> /dev/null; then
        clip.exe
    elif command -v clip &> /dev/null; then
        clip
    else
        cat > /dev/null
    fi
}

is_port_in_use() {
    local port=$1
    if command -v lsof &> /dev/null; then
        lsof -i:$port -t >/dev/null 2>&1
    elif command -v netstat.exe &> /dev/null; then
        netstat.exe -ano | grep -E ":$port\s" >/dev/null 2>&1
    elif command -v netstat &> /dev/null; then
        netstat -ano | grep -E ":$port\s" >/dev/null 2>&1
    else
        return 1 # Fallback, assume not in use
    fi
}

# ==========================================
# 1. AUTO-UPDATER
# ==========================================
check_for_updates() {
    local CACHE_BUST="?t=$(date +%s)"
    local REMOTE_VERSION=$(curl -sL "$REPO_RAW_URL/aws-tools.sh${CACHE_BUST}" | grep '^VERSION=' | cut -d'"' -f2)
    
    if [ -n "$REMOTE_VERSION" ] && [ "$REMOTE_VERSION" != "$VERSION" ]; then
        echo "🔄 Phát hiện phiên bản mới: v$REMOTE_VERSION (Hiện tại: v$VERSION)"
        echo "⬇️  Đang tự động cập nhật..."
        curl -sL "$REPO_RAW_URL/aws-tools.sh${CACHE_BUST}" -o "$HOME/scripts/aws-tools.sh"
        curl -sL "$REPO_RAW_URL/ssh-manager.py${CACHE_BUST}" -o "$HOME/scripts/ssh-manager.py"
        curl -sL "$REPO_RAW_URL/ssm.sh${CACHE_BUST}" -o "$HOME/scripts/ssm.sh"
        chmod +x "$HOME/scripts/aws-tools.sh"
        chmod +x "$HOME/scripts/ssh-manager.py"
        chmod +x "$HOME/scripts/ssm.sh"
        echo "✅ Cập nhật thành công! Đang khởi động lại tool..."
        source "$HOME/scripts/aws-tools.sh" "$@"
        return 99 2>/dev/null || exit 99
    elif [ ! -x "$HOME/scripts/ssm.sh" ]; then
        mkdir -p "$HOME/scripts"
        curl -sL "$REPO_RAW_URL/ssm.sh${CACHE_BUST}" -o "$HOME/scripts/ssm.sh"
        chmod +x "$HOME/scripts/ssm.sh"
    fi
}

# ==========================================
# 2. AUTO-CONFIG SETUP
# ==========================================
setup_aws_config() {
    local config_file="$HOME/.aws/config"
    local env_file="$HOME/.aws/aws-tools.env"
    
    if [ ! -f "$env_file" ]; then
        echo "❌ Lỗi: Không tìm thấy file cấu hình bảo mật (~/.aws/aws-tools.env)."
        echo "Vui lòng cài đặt lại kèm file secret.txt!"
        return 1 2>/dev/null || exit 1
    fi
    source "$env_file"

    if ! grep -q "\[profile prod\]" "$config_file" 2>/dev/null; then
        echo "=================================================="
        echo "⚙️  TỰ ĐỘNG KHỞI TẠO CẤU HÌNH AWS LẦN ĐẦU..."
        echo "=================================================="
        printf "👉 Nhập User ARN của bạn (VD: arn:aws:iam::123456789:user/user): "
        read IAM_USER_ARN
        
        if [ -z "$IAM_USER_ARN" ]; then
            echo "❌ Cần User ARN để tiếp tục."
            return 1 2>/dev/null || exit 1
        fi
        
        # Tự động sửa lỗi nếu người dùng nhập nhầm chuỗi STS Assumed Role (copy từ góc phải AWS Console)
        if [[ "$IAM_USER_ARN" == *"sts"* ]] || [[ "$IAM_USER_ARN" == *"assumed-role"* ]]; then
            local ACCOUNT_ID=$(echo "$IAM_USER_ARN" | awk -F':' '{print $5}')
            local USERNAME=$(echo "$IAM_USER_ARN" | awk -F'/' '{print $NF}')
            IAM_USER_ARN="arn:aws:iam::${ACCOUNT_ID}:user/${USERNAME}"
            echo "⚠️  Phát hiện nhập nhầm STS Role. Đã tự động sửa thành: $IAM_USER_ARN"
        fi
        
        local ARN_PREFIX=$(echo "$IAM_USER_ARN" | awk -F'user/' '{print $1}')
        local IAM_USER=$(echo "$IAM_USER_ARN" | awk -F'user/' '{print $2}')
        local DEV_ROLE="${ARN_PREFIX}role/${DEV_ROLE_NAME}"
        local PROD_ROLE="${ARN_PREFIX}role/${PROD_ROLE_NAME}"
        
        mkdir -p "$HOME/.aws"
        
        if [ -f "$config_file" ]; then
            local bk_file="${config_file}_bk_$(date +%Y%m%d_%H%M%S)"
            cp "$config_file" "$bk_file"
            echo "📁 Đã backup file cấu hình cũ sang: $bk_file"
        fi
        
        cat <<EOF_CONFIG > "$config_file"
[profile base]
region = ap-northeast-1
login_session = $IAM_USER_ARN

[default]
source_profile = base
role_arn = $DEV_ROLE
role_session_name = $IAM_USER
region = ap-northeast-1

[profile prod]
source_profile = base
role_arn = $PROD_ROLE
role_session_name = $IAM_USER
region = ap-northeast-1

[profile mfa]
region = ap-northeast-1

[profile scm]
region = ap-northeast-1
EOF_CONFIG
        echo "✅ Khởi tạo cấu hình AWS thành công!"
        echo "=================================================="
    fi
}

# ==========================================
# 3. DB TUNNEL & DBEAVER CONNECT LOGIC
# ==========================================
# ==========================================
# DYNAMIC DB DISCOVERY
# ==========================================
if [ -n "$ZSH_VERSION" ]; then
    DB_KEYS=($(set | grep "^DB_HOST_" | awk -F'=' '{print $1}' | sed 's/DB_HOST_//'))
else
    DB_KEYS=($(env | grep "^DB_HOST_" | awk -F'=' '{print $1}' | sed 's/DB_HOST_//'))
    if [ ${#DB_KEYS[@]} -eq 0 ]; then
        DB_KEYS=($(set | grep "^DB_HOST_" | awk -F'=' '{print $1}' | sed 's/DB_HOST_//'))
    fi
fi

get_db_config() {
    local target=$(echo "$1" | tr 'a-z' 'A-Z')
    STATIC_PASS=""
    STATIC_USER=""
    DB_USER=""
    TOKEN=""
    
    eval "DB_HOST=\"\$DB_HOST_$target\""
    eval "DB_TOKEN_HOST=\"\$DB_TOKEN_HOST_$target\""
    eval "DB_PORT=\"\$DB_PORT_$target\""
    eval "LOCAL_PORT=\"\$LOCAL_PORT_$target\""
    eval "STATIC_USER=\"\$DB_USER_$target\""
    eval "STATIC_PASS=\"\$DB_PASS_$target\""
    eval "DB_DRIVER=\"\$DB_DRIVER_$target\""
    eval "DB_NAME=\"\$DB_NAME_$target\""
    eval "DBEAVER_NAME=\"\$DBEAVER_NAME_$target\""

    if [ -z "$DB_TOKEN_HOST" ]; then DB_TOKEN_HOST="$DB_HOST"; fi

    if [ -z "$DB_PORT" ]; then DB_PORT="3306"; fi
    if [ -z "$LOCAL_PORT" ]; then LOCAL_PORT="3306"; fi
    if [ -z "$DB_DRIVER" ]; then DB_DRIVER="mysql8"; fi
    if [ -z "$DBEAVER_NAME" ]; then DBEAVER_NAME="${1}_Auto"; fi

    if [ -z "$DB_HOST" ]; then
        echo "❌ Lỗi: Không tìm thấy DB_HOST_$target trong cấu hình!"
        return 1 2>/dev/null || exit 1
    fi
}

# ==========================================
# 3. SSM HELPER & DB TUNNEL (NO BASTION)
# ==========================================
get_ssm_script() {
    local ssm_script="$HOME/scripts/ssm.sh"
    if [ ! -x "$ssm_script" ]; then
        local script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" >/dev/null 2>&1 && pwd)"
        if [ -x "$script_dir/ssm.sh" ]; then
            ssm_script="$script_dir/ssm.sh"
        else
            mkdir -p "$HOME/scripts"
            curl -sL "$REPO_RAW_URL/ssm.sh?t=$(date +%s)" -o "$HOME/scripts/ssm.sh"
            chmod +x "$HOME/scripts/ssm.sh"
            ssm_script="$HOME/scripts/ssm.sh"
        fi
    fi
    echo "$ssm_script"
}

resolve_ssm_target() {
    local kw="$1"
    local interactive="${2:-0}"
    if [[ "$kw" == i-* ]]; then
        echo "$kw"
        return 0
    fi

    local ec2 ssm rows exact count pick
    ec2=$(aws --profile prod ec2 describe-instances \
        --filters Name=instance-state-name,Values=running \
        --query 'Reservations[].Instances[].[InstanceId, (Tags[?Key==`Name`].Value)[0] || `-`, PrivateIpAddress || `-`]' \
        --output text 2>/dev/null)
    if [ -z "$ec2" ]; then
        echo "❌ Lỗi: Không lấy được danh sách EC2 với profile 'prod'." >&2
        return 1
    fi

    ssm=$(aws --profile prod ssm describe-instance-information \
        --query 'InstanceInformationList[].[InstanceId,PingStatus]' \
        --output text 2>/dev/null)

    rows=$(awk -F'\t' -v OFS='\t' -v k="$(echo "$kw" | tr '[:upper:]' '[:lower:]')" '
        NR==FNR { st[$1]=$2; next }
        $1 != "" {
            status = ($1 in st ? st[$1] : "no-ssm")
            if (status == "Online" && (k == "" || index(tolower($2), k) || index($1, k))) {
                print $1, $2, $3, status
            }
        }
    ' <(printf '%s\n' "$ssm") <(printf '%s\n' "$ec2") | sort -t$'\t' -k2,2)

    if [ -z "$rows" ]; then
        echo "❌ Lỗi: Không tìm thấy EC2 SSM Online khớp '$kw'." >&2
        return 1
    fi

    exact=$(printf '%s\n' "$rows" | awk -F'\t' -v k="$kw" 'tolower($2)==tolower(k)')
    [ -n "$exact" ] && rows="$exact"

    count=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
    if [ "$count" -eq 1 ]; then
        printf '%s\n' "$rows" | awk -F'\t' '{printf "→ %s (%s, %s)\n", $2, $1, $4}' >&2
        printf '%s\n' "$rows" | cut -f1
        return 0
    fi

    if [ "$interactive" = "1" ] && [ -t 0 ]; then
        echo "Có $count instance SSM Online khớp '$kw':" >&2
        printf '%s\n' "$rows" | awk -F'\t' '{printf "  %2d) %-45s %-20s %-16s %s\n", NR, $2, $1, $3, $4}' >&2
        printf "👉 Chọn (1-%s): " "$count" >&2
        read pick </dev/tty
        if ! [[ "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "$count" ]; then
            echo "❌ Lựa chọn không hợp lệ." >&2
            return 1
        fi
        printf '%s\n' "$rows" | sed -n "${pick}p" | cut -f1
    else
        printf '%s\n' "$rows" | head -n 1 | awk -F'\t' '{printf "→ %s (%s, %s)\n", $2, $1, $4}' >&2
        printf '%s\n' "$rows" | head -n 1 | cut -f1
    fi
}

run_tunnel() {
    local target=$1
    local via="${2:-}"
    export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
    local ssm_script="$(get_ssm_script)"
    if [ -x "$ssm_script" ]; then
        if [ -n "$via" ]; then
            "$ssm_script" -p prod db "$target" "$via"
        else
            "$ssm_script" -p prod db "$target"
        fi
        return $?
    fi
    echo "❌ Lỗi: Không tìm thấy ssm.sh."
    return 1 2>/dev/null || exit 1
}

# ==========================================
# 3.1 DBeaver TOKEN GENERATOR
# ==========================================
run_dbeaver() {
    local target=$1
    local via="${2:-$(echo "$target" | cut -d_ -f1 | tr '[:upper:]' '[:lower:]')}"
    export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
    get_db_config "$target" || return 1
    
    if ! is_port_in_use "$LOCAL_PORT"; then
        local ssm_target
        ssm_target=$(resolve_ssm_target "$via" 0) || return 1
        echo "⏳ Tunnel chưa mở! Đang tự động mở ngầm Port Forwarding tới $target qua $ssm_target..."
        aws ssm start-session \
            --target "$ssm_target" \
            --document-name AWS-StartPortForwardingSessionToRemoteHost \
            --parameters "{\"host\":[\"$DB_HOST\"],\"portNumber\":[\"$DB_PORT\"],\"localPortNumber\":[\"$LOCAL_PORT\"]}" \
            --profile prod > /dev/null 2>&1 &
        sleep 3
    fi

    if [ -n "$STATIC_PASS" ]; then
        TOKEN="$STATIC_PASS"
        if [ -n "$STATIC_USER" ]; then DB_USER="$STATIC_USER"; fi
        echo "✅ Lấy mật khẩu tĩnh thành công!"
    else
        CURRENT_USER=$(aws sts get-caller-identity --query Arn --output text --profile base 2>/dev/null | awk -F/ '{print $NF}')
        TOKEN=$(aws rds generate-db-auth-token \
            --hostname "$DB_TOKEN_HOST" \
            --port "$DB_PORT" \
            --region "ap-northeast-1" \
            --username "$CURRENT_USER" \
            --profile base 2>/dev/null)
    fi

    if [ -n "$TOKEN" ]; then
        echo -n "$TOKEN" | copy_to_clipboard
        if [ -n "$STATIC_PASS" ]; then
            echo "✅ Tunnel đã mở & Mật khẩu đã copy vào Clipboard!"
        else
            echo "✅ Tunnel đã mở & Token đã copy vào Clipboard! (User: $CURRENT_USER)"
        fi
    else
        echo "❌ Lỗi: Không lấy được DB Token!"
        return 1 2>/dev/null || exit 1
    fi
}

# ==========================================
# 3.5 AUTO DBEAVER (ZERO-CONFIG CLI)
# ==========================================
run_auto_dbeaver() {
    local target=$1
    local via="${2:-$(echo "$target" | cut -d_ -f1 | tr '[:upper:]' '[:lower:]')}"
    export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
    get_db_config "$target" || return 1
    
    if ! is_port_in_use "$LOCAL_PORT"; then
        local ssm_target
        ssm_target=$(resolve_ssm_target "$via" 1) || return 1
        echo "⏳ Tunnel chưa mở! Đang tự động mở ngầm Port Forwarding tới $target qua $ssm_target..."
        aws ssm start-session \
            --target "$ssm_target" \
            --document-name AWS-StartPortForwardingSessionToRemoteHost \
            --parameters "{\"host\":[\"$DB_HOST\"],\"portNumber\":[\"$DB_PORT\"],\"localPortNumber\":[\"$LOCAL_PORT\"]}" \
            --profile prod > /dev/null 2>&1 &
        sleep 3
    fi

    if [ -n "$STATIC_PASS" ]; then
        TOKEN="$STATIC_PASS"
        if [ -n "$STATIC_USER" ]; then DB_USER="$STATIC_USER"; fi
        echo "✅ Lấy mật khẩu tĩnh thành công!"
    else
        CURRENT_USER=$(aws sts get-caller-identity --query Arn --output text --profile base 2>/dev/null | awk -F/ '{print $NF}')
        DB_USER="$CURRENT_USER"
        TOKEN=$(aws rds generate-db-auth-token \
            --hostname "$DB_TOKEN_HOST" \
            --port "$DB_PORT" \
            --region "ap-northeast-1" \
            --username "$CURRENT_USER" \
            --profile base 2>/dev/null)
        echo "✅ Sinh IAM Token thành công!"
    fi

    if [ -n "$TOKEN" ]; then
        echo "🚀 Đang gọi DBeaver mở Database $target..."
        
        local db_param=""
        if [ -n "$DB_NAME" ]; then 
            db_param="|database=$DB_NAME"
        fi
        
        # MacOS
        if [ -d "/Applications/DBeaver.app" ]; then
            local data_arg=""
            if [ -f "$HOME/Library/DBeaverData/.workspaces" ]; then
                local workspace_path=$(head -n 1 "$HOME/Library/DBeaverData/.workspaces")
                if [ -n "$workspace_path" ] && [ -d "$workspace_path" ]; then
                    data_arg="-data \"$workspace_path\""
                fi
            fi
            # Use create=false so it reuses the existing connection and its SSL config
            eval "/Applications/DBeaver.app/Contents/MacOS/dbeaver $data_arg -con \"driver=$DB_DRIVER|name=$DBEAVER_NAME|user=$DB_USER|password=$TOKEN${db_param}|create=false\"" &
        # Windows Git Bash
        elif command -v dbeaver-cli &> /dev/null; then
            dbeaver-cli -con "driver=$DB_DRIVER|name=$DBEAVER_NAME|user=$DB_USER|password=$TOKEN${db_param}|create=false" &
        else
            echo "❌ Lỗi: Không tìm thấy DBeaver trên máy."
        fi
    else
        echo "❌ Lỗi: Không lấy được DB Token!"
        return 1 2>/dev/null || exit 1
    fi
}

# ==========================================
# 4. SSM DIRECT CONNECT (NO BASTION)
# ==========================================
run_ssm_connect() {
    local ssm_script="$(get_ssm_script)"
    if [ ! -x "$ssm_script" ]; then
        echo "❌ Không tìm thấy ssm.sh"
        return 1
    fi
    local ssm_kw ssm_user_ans
    printf "👉 Tên instance (một phần tag Name, VD: illust, photo; Enter = tất cả): "
    read ssm_kw
    printf "👉 Vào thẳng user ec2-user? (Y/n): "
    read ssm_user_ans
    if [ "$ssm_user_ans" = "n" ] || [ "$ssm_user_ans" = "N" ]; then
        "$ssm_script" -p prod connect "$ssm_kw"
    else
        "$ssm_script" -p prod connect "$ssm_kw" -u ec2-user
    fi
}

# ==========================================
# 4.1 SSH SERVERS & VS CODE MANAGER (CRUD)
# ==========================================
manage_ssh_servers() {
    local helper_script="$HOME/scripts/ssh-manager.py"
    if [ ! -f "$helper_script" ]; then
        helper_script="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" >/dev/null 2>&1 && pwd)/ssh-manager.py"
    fi
    if [ ! -f "$helper_script" ]; then
        curl -sL "$REPO_RAW_URL/ssh-manager.py?t=$(date +%s)" -o "$HOME/scripts/ssh-manager.py"
        chmod +x "$HOME/scripts/ssh-manager.py"
        helper_script="$HOME/scripts/ssh-manager.py"
    fi
    python3 "$helper_script"
}

# ==========================================
# 1. MULTI-ACCOUNT LOGIN & CODECOMMIT GIT SYNC
# ==========================================
get_aws_region() {
    local profile="$1"
    local region=""
    if [ -n "$profile" ]; then
        region=$(aws configure get region --profile "$profile" 2>/dev/null)
    fi
    if [ -z "$region" ]; then
        region=$(aws configure get region 2>/dev/null)
    fi
    if [ -z "$region" ]; then
        region="${AWS_REGION:-${AWS_DEFAULT_REGION:-ap-northeast-1}}"
    fi
    printf '%s' "$region"
}

sync_codecommit_git_config() {
    local profile="${1:-default}"
    local region
    region=$(get_aws_region "$profile")
    local cc_url="${CODECOMMIT_URL:-https://git-codecommit.${region}.amazonaws.com}"
    cc_url="${cc_url%/}"

    if ! command -v git &> /dev/null; then
        echo "⚠️  Không tìm thấy lệnh 'git'. Bỏ qua bước tự cấu hình ~/.gitconfig."
        return 0
    fi

    git config --global "credential.${cc_url}.UseHttpPath" true
    git config --global --unset-all "credential.${cc_url}.helper" 2>/dev/null
    git config --global --add "credential.${cc_url}.helper" ""
    git config --global --add "credential.${cc_url}.helper" '!aws --profile default codecommit credential-helper $@'

    if [ "$profile" = "default" ] || [ "$profile" = "base" ]; then
        echo "✅ Đã cấu hình Git CodeCommit mặc định dùng profile 'default' cho $cc_url"
        return 0
    fi

    local cc_url_regex
    cc_url_regex=$(printf '%s' "$cc_url" | sed 's/\./\\./g')
    git config --global --get-regexp "^credential\.${cc_url_regex}/v1/repos/.*\.helper$" 2>/dev/null | while IFS= read -r line; do
        if [[ "$line" == *"--profile ${profile} "* ]]; then
            local key="${line%% *}"
            git config --global --unset-all "$key" 2>/dev/null
        fi
    done

    local repos
    repos=$(aws codecommit list-repositories --profile "$profile" --query 'repositories[].repositoryName' --output text 2>/dev/null)
    if [ -z "$repos" ] || [ "$repos" = "None" ]; then
        echo "⚠️  Không tìm thấy repo CodeCommit nào cho profile '$profile' (vẫn giữ mặc định 'default')."
        return 0
    fi

    local repo_list
    repo_list=$(printf '%s\n' "$repos" | tr '\t' '\n' | sed '/^$/d')
    local count
    count=$(printf '%s\n' "$repo_list" | wc -l | tr -d ' ')

    printf '%s\n' "$repo_list" | while IFS= read -r repo; do
        [ -z "$repo" ] && continue
        local repo_url="${cc_url}/v1/repos/${repo}"
        git config --global --unset-all "credential.${repo_url}.helper" 2>/dev/null
        git config --global --add "credential.${repo_url}.helper" ""
        git config --global --add "credential.${repo_url}.helper" "!aws --profile ${profile} codecommit credential-helper \$@"
    done

    echo "✅ Đã cấu hình Git tự động dùng profile '$profile' cho $count repo CodeCommit (mặc định vẫn giữ 'default')."
}

run_base_login() {
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
    local cred_file="$HOME/.aws/credentials"
    if [ -f "$cred_file" ]; then
        mv "$cred_file" "${cred_file}_bk_$(date +%Y%m%d_%H%M%S)"
        echo "🗑️  Đã vô hiệu hóa file credentials cũ (chuyển thành credentials_bk) để an toàn 100%!"
    fi

    echo "🌍 Đang khởi động trình duyệt để đăng nhập SSO (account chính: base/default)..."
    aws login --profile base
    if [ $? -eq 0 ]; then
        echo "✅ Đăng nhập Web thành công!"
        aws sts get-caller-identity
        sync_codecommit_git_config "default"
    else
        echo "❌ Đăng nhập thất bại."
        return 1
    fi
}

run_profile_login() {
    local profile="${1:-scm}"
    if ! [[ "$profile" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        echo "❌ Tên profile không hợp lệ: '$profile' (chỉ dùng chữ, số, '-' hoặc '_')."
        return 1
    fi

    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
    local config_file="$HOME/.aws/config"

    mkdir -p "$HOME/.aws"
    if ! grep -q "^\[profile ${profile}\]" "$config_file" 2>/dev/null; then
        local default_region
        default_region=$(get_aws_region)
        cat <<EOF_PROFILE >> "$config_file"

[profile ${profile}]
region = ${default_region}
EOF_PROFILE
        echo "⚙️  Đã thêm [profile ${profile}] vào $config_file"
    fi

    echo "🌍 Đang khởi động trình duyệt để đăng nhập AWS (profile: ${profile})..."
    echo "👉 Lưu ý: Chọn đúng tài khoản ${profile} trên trình duyệt."
    aws login --profile "$profile"
    if [ $? -eq 0 ]; then
        echo "✅ Đăng nhập AWS (profile: ${profile}) thành công!"
        aws sts get-caller-identity --profile "$profile"
        sync_codecommit_git_config "$profile"
    else
        echo "❌ Đăng nhập thất bại."
        return 1
    fi
}

run_login_menu() {
    local target="$1"
    if [ -n "$target" ]; then
        case "$target" in
            "base"|"default") run_base_login ;;
            "scm") run_profile_login "scm" ;;
            "all")
                run_base_login || return 1
                printf "👉 Hãy chuyển sang account SCM trên trình duyệt rồi nhấn [Enter] để tiếp tục..."
                read _
                run_profile_login "scm"
                ;;
            *) run_profile_login "$target" ;;
        esac
        return $?
    fi

    echo "=================================================="
    echo "🔑 ĐĂNG NHẬP AWS (MULTI-ACCOUNT)"
    echo "=================================================="
    echo "1) Account chính (base / default) - SSM, DB, DBeaver & CodeCommit acc chính"
    echo "2) Account SCM (scm) - AWS CodeCommit acc SCM"
    echo "3) Cả 2 account (base + scm) - Đăng nhập lần lượt để dùng song song"
    echo "4) Thêm / đăng nhập account khác (nhập tên profile)"
    echo "=================================================="
    printf "👉 Chọn [1-4]: "
    read LOGIN_CHOICE

    if [ "$LOGIN_CHOICE" = "1" ]; then
        run_base_login
    elif [ "$LOGIN_CHOICE" = "2" ]; then
        run_profile_login "scm"
    elif [ "$LOGIN_CHOICE" = "3" ]; then
        run_base_login || return 1
        printf "👉 Hãy chuyển sang account SCM trên trình duyệt rồi nhấn [Enter] để tiếp tục..."
        read _
        run_profile_login "scm"
    elif [ "$LOGIN_CHOICE" = "4" ]; then
        printf "👉 Nhập tên profile muốn đăng nhập (VD: scm2): "
        read CUSTOM_PROFILE
        if [ -z "$CUSTOM_PROFILE" ]; then
            echo "❌ Tên profile không được để trống."
            return 1
        fi
        run_profile_login "$CUSTOM_PROFILE"
    else
        echo "❌ Lựa chọn không hợp lệ."
        return 1
    fi
}

run_menu() {
    echo "=================================================="
    echo "🚀 BẢNG ĐIỀU KHIỂN TRUNG TÂM (AWS TOOLS) v$VERSION"
    echo "=================================================="
    echo "--- ĐĂNG NHẬP ---"
    echo "1. 🔑 Đăng nhập AWS (Multi-Account: Chính / SCM CodeCommit / Thêm account)"
    echo "👉 Lần sử dụng tool đầu tiên: rm -rf ~/.aws/login/cache/*"
    echo "👉 Switch back role đang dùng ở web về lại default"
    echo "--- KẾT NỐI SERVER & DB (SSM) ---"
    echo "2. 🔌 Kết nối thẳng EC2 qua Session Manager (illust, photo, sso, ...)"
    echo "3. 🛢️  Mở đường hầm (Tunnel) tới Database qua EC2 (không cần Bastion)"
    echo "4. 🚀 Auto-Connect DBeaver (Không cần Setup DBeaver)"
    echo "5. 💻 Quản lý & Kết nối SSH Server / VS Code (CRUD)"
    echo "6. ⚡ Mở nhanh Web + SSO lần gần nhất (1-Click, không hỏi)"
    echo "7. 🌐 Mở / đổi cấu hình Web test & SSO"
    echo "=================================================="
    printf "👉 Chọn [1-7]: "
    read MENU_CHOICE

    if [ "$MENU_CHOICE" = "1" ]; then
        run_login_menu
    elif [ "$MENU_CHOICE" = "2" ]; then
        run_ssm_connect
    elif [ "$MENU_CHOICE" = "3" ]; then
        local ssm_script="$(get_ssm_script)"
        if [ -x "$ssm_script" ]; then
            "$ssm_script" -p prod db
        else
            echo "❌ Không tìm thấy ssm.sh"
        fi
    elif [ "$MENU_CHOICE" = "4" ]; then
        echo "Chọn DB muốn Auto-Connect:"
        local j=1
        for key in "${DB_KEYS[@]}"; do
            local display_name=$(echo "$key" | tr 'A-Z' 'a-z')
            eval "local port=\"\$LOCAL_PORT_$key\""
            if [ -z "$port" ]; then port="3306"; fi
            echo "$j) $display_name (Port $port)"
            j=$((j+1))
        done
        printf "👉 Chọn (1-$((j-1))): "
        read DB_CHOICE
        
        if [[ "$DB_CHOICE" -ge 1 && "$DB_CHOICE" -lt $j ]]; then
            local current_j=1
            for key in "${DB_KEYS[@]}"; do
                if [ "$current_j" -eq "$DB_CHOICE" ]; then
                    local target=$(echo "$key" | tr 'A-Z' 'a-z')
                    run_auto_dbeaver "$target"
                    break
                fi
                current_j=$((current_j+1))
            done
        else
            echo "❌ Lựa chọn không hợp lệ."
        fi
    elif [ "$MENU_CHOICE" = "5" ]; then
        manage_ssh_servers
    elif [ "$MENU_CHOICE" = "6" ]; then
        local ssm_script="$(get_ssm_script)"
        if [ -x "$ssm_script" ]; then
            "$ssm_script" -p prod web -q
        else
            echo "❌ Không tìm thấy ssm.sh"
        fi
    elif [ "$MENU_CHOICE" = "7" ]; then
        local ssm_script="$(get_ssm_script)"
        if [ -x "$ssm_script" ]; then
            "$ssm_script" -p prod web
        else
            echo "❌ Không tìm thấy ssm.sh"
        fi
    else
        echo "❌ Không hợp lệ."
    fi
}

# ==========================================
# ROUTER
# ==========================================
check_for_updates
if [ $? -eq 99 ]; then return 0 2>/dev/null || exit 0; fi

case "$1" in
    "login") run_login_menu "$2" ;;
    "tunnel") run_tunnel "$2" "$3" ;;
    "dbeaver") run_dbeaver "$2" "$3" ;;
    "ssh") shift; "$(get_ssm_script)" -p prod connect "$@" ;;
    "web") shift; "$(get_ssm_script)" -p prod web "$@" ;;
    "go") "$(get_ssm_script)" -p prod web -q ;;
    "ssm") shift; "$(get_ssm_script)" "$@" ;;
    "scm"|"git-login") run_profile_login "scm" ;;
    "ssh-server"|"server") manage_ssh_servers ;;
    *) 
        setup_aws_config
        run_menu 
        ;;
esac