# AWS Tools (Monolithic)

Bộ công cụ tự động hoá thao tác đăng nhập AWS, kết nối thẳng EC2 và kết nối Database qua **AWS Session Manager (SSM)** (không cần Bastion Host / SSH key mở port).

## 1. Yêu cầu hệ thống (Prerequisites)
Trước khi cài đặt Tool, máy bạn CẦN có sẵn 3 công cụ cốt lõi:
1. **AWS CLI v2**: Cung cấp các lệnh gọi AWS.
2. **Session Manager Plugin**: Cung cấp công nghệ mở Tunnel bảo mật (Bắt buộc).
3. **jq**: Dùng để tạo tham số JSON an toàn cho `ssm.sh`.

**Cài đặt trên Mac (Dùng Homebrew):**
```bash
brew install awscli jq
brew install --cask session-manager-plugin
```
*(Đối với Windows, vui lòng tải bộ cài `.exe` hoặc `.msi` từ trang chủ AWS).*

## 2. Cài đặt Tool
Vì lý do bảo mật, Tool này không chứa các thông tin nhạy cảm (Endpoint DB, Role name).
Bạn cần xin file `secret.txt` từ Leader hoặc tải về máy, sau đó chạy lệnh cài đặt kèm theo đường dẫn file đó:
```bash
# Thay /đường/dẫn/tới/secret.txt bằng đường dẫn thực tế trên máy bạn
bash <(curl -sL "https://raw.githubusercontent.com/thang-brian/aws-tool/refs/heads/master/install.sh") /đường/dẫn/tới/secret.txt
# Lệnh cài đặt sẽ tự động lưu bí mật vào ~/.aws/aws-tools.env và hướng dẫn bạn nạp lại shell.
aws-tools
```
Lần đầu chạy, tool sẽ yêu cầu bạn nhập `Username` để tự động khởi tạo cấu hình `~/.aws/config`.

## 3. Cách sử dụng (Hằng ngày)
Gõ lệnh `aws-tools` (hoặc lệnh cũ `aws-login` đều được) để mở Bảng Menu trung tâm:
```bash
aws-tools
```
Tại Menu, bạn chọn **1** để xác thực Web/SSO (hỗ trợ Multi-Account: account chính `base`, account `scm` CodeCommit, hoặc thêm account khác chạy song song), sau đó:
- **2**: Kết nối thẳng EC2 qua Session Manager (`illust`, `photo`, `sso`, ...)
- **3**: Mở đường hầm (Tunnel) tới Database qua EC2 có SSM `Online` (không cần Bastion)
- **4**: Auto-Connect DBeaver
- **5**: Quản lý & kết nối SSH Server / VS Code (trực tiếp qua SSM)

## 4. Tích hợp thẳng vào DBeaver (Kết nối 1-Click)
Đây là tính năng tiện lợi nhất. Bạn **không cần mở Terminal**, chỉ cần cấu hình thẳng vào DBeaver.
1. Mở Edit Connection của Database trong DBeaver.
2. Tại mục **Server Host**, điền: `localhost`
3. Tại mục **Port**, điền Port tương ứng: `illust` (5432), `photo` (3306), `common` (3307), `common_test` (3308).
4. Tại mục **Shell Commands** -> **Before connection**, dán đoạn lệnh sau:
   ```bash
   /bin/zsh -c "~/scripts/aws-tools.sh dbeaver <tên_db>"
   # Ví dụ: /bin/zsh -c "~/scripts/aws-tools.sh dbeaver photo"
   ```
5. Đảm bảo tab **SSH Tunnel** trong DBeaver đã bị tắt.

Mỗi khi click Connect, tool sẽ tự mở đường hầm ngầm và copy mật khẩu Token vào Clipboard. Bạn chỉ cần nhấn `Cmd + V` để dán vào ô Password.

## 5. Dùng với DataGrip / Terminal
Nếu bạn dùng tool khác không có tính năng Before Connection, bạn có thể gọi các lệnh tắt từ Terminal:
- `aws-tools ssm list [từ_khóa]` (Liệt kê EC2 đang chạy & trạng thái SSM)
- `aws-tools ssh <tên|id> [-u ec2-user]` (Kết nối thẳng EC2 qua SSM, không cần Bastion)
- `aws-tools ssm run <tên|id> [-a] -- '<lệnh>'` (Chạy lệnh từ xa qua SSM)
- `aws-tools ssm forward <tên|id> [host:]port [local_port]` (Port forwarding bất kỳ qua SSM)
- `aws-tools tunnel photo [instance_trung_gian]` (Mở hầm DB photo qua EC2 có SSM Online)
- `aws-tools dbeaver common [instance_trung_gian]` (Mở hầm & Copy Token DB common)
- `aws-tools server` (Quản lý CRUD Server EC2 & VS Code qua SSM)
- `aws-tools login [base|scm|all|<profile>]` (Đăng nhập Multi-Account & tự đồng bộ Git CodeCommit)
- `aws-tools scm` (Đăng nhập nhanh AWS CodeCommit profile `scm` & tự cấu hình Git)

## 6. Code trực tiếp trên Server EC2 qua VS Code (SSH FS)
Tool hỗ trợ mount thẳng thư mục code trên Server EC2 (kể cả Amazon Linux 2 cũ) vào VS Code qua giao thức SSH FS (SFTP) mà không cần cài đặt bất kỳ bộ cài nào lên Server:
1. Mở `aws-tools` chọn **5** (hoặc gõ `aws-tools server`).
2. Chọn số server muốn làm việc -> chọn **[2]** để bật Tunnel ngầm (hiện icon 🟢).
3. Trên **VS Code**:
   - Bấm: `Cmd + Shift + P` -> gõ `SSH FS: Add as Workspace folder` -> chọn tên server.
   - Toàn bộ cây thư mục code dự án sẽ xuất hiện trên thanh Explorer bên trái để chỉnh sửa trực tiếp.
4. Mở **Terminal**:
   - Bấm `Ctrl + ~` -> bấm mũi tên xổ xuống `v` ở góc phải Terminal -> chọn tên server để vào thẳng thư mục dự án với quyền user `git`!

