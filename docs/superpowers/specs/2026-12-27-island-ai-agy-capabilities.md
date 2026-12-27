# Khả năng tích hợp Island AI với Antigravity

**Ngày đối chiếu** — 27/12/2026. Kho mã `935ced9` trên Linux, Antigravity CLI 1.6.4. Đây là kết quả nghiên cứu trước triển khai theo [kế hoạch Project, Agent và Remote](../plans/2026-12-27-island-ai-project-agent-remote.md). Chưa thử trực tuyến bằng tài khoản.

## Quyết định hiện tại

| Phạm vi | Kết luận | Việc được đề xuất tiếp theo |
| --- | --- | --- |
| Agent sửa tệp, chạy lệnh và nhận phê duyệt | Google mô tả chính thức cho ACP. Island hiện khóa công cụ. | Ưu tiên kiểm chứng Agent qua ACP trong phiên riêng với tệp mẫu, giữ nguyên Isolated Chat. |
| Chọn và tạo Project qua CLI | CLI có cờ mở theo ID và tạo Project mới. | Xác minh từng thao tác và ID trả về trước khi hiển thị trong Island. |
| Lịch sử Island và phiên CLI | ACP hỗ trợ một số thao tác với phiên CLI theo khả năng máy chủ. | Kiểm tra lọc theo Project, tải lại và tiếp tục đúng cuộc chat. |
| Remote Control từ web và điện thoại | Google hỗ trợ cho App và phiên CLI tương tác. Chưa xác minh được cách gắn Remote vào chính phiên ACP của Island. | Kiểm chứng riêng liên kết phiên CLI và khả năng nối lại cùng ID. Không dùng daemon toàn máy thay cho Remote từng chat. |

**Cách hiểu bảng** — Google mô tả một chức năng trên CLI chưa đủ để kết luận client QML có thể điều khiển nó. Mục chưa tìm thấy tài liệu vẫn bị khóa cho tới khi có căn cứ chính thức và kiểm chứng tương thích. Các giới hạn của ACP dưới đây chỉ áp dụng cho đường tích hợp đó.

## G0 · Điều khoản và phạm vi áp dụng

[Điều khoản Google Antigravity, mục 4–6](https://antigravity.google/terms/) và [FAQ](https://antigravity.google/docs/faq/) cho phép một giao diện bên thứ ba dùng runtime nguyên bản qua giao diện được hỗ trợ như ACP. Antigravity phải tự xử lý đăng nhập và quyền tài khoản. Không lấy token, dùng lại quyền lợi để gọi mô hình trực tiếp, biến runtime thành dịch vụ suy luận thô, sửa runtime hoặc chia sẻ quyền sử dụng giữa nhiều người.

- **Đối với mỗi thao tác** chỉ dùng cơ chế có tài liệu cho đúng mục đích. Không thăm dò server, endpoint nội bộ, kho hội thoại hoặc cấu hình đăng nhập. Không thu thập URL có bí mật. Áp dụng cả cho máy thử.
- **Trước thử nghiệm thật** xác nhận điều kiện tài khoản, quản trị tổ chức, thiết bị và loại mô hình qua giao diện chính thức. Đối chiếu [hạn mức và tín dụng](https://antigravity.google/docs/plans/). Khi chưa bảo đảm không dùng tín dụng trả phí, hết hạn mức hoặc gặp từ chối thì dừng. Không đổi tài khoản hay phương thức để thử tiếp.
- **Khi có thay đổi** về CLI, điều khoản hoặc quyền tài khoản, kiểm tra lại tài liệu cho từng thao tác trước khi bật. Tài liệu trực tuyến có thể mô tả bản mới hơn 1.6.4. Chưa có kết luận tuân thủ cho tài khoản cụ thể hay toàn bộ sản phẩm.
- **Trong nghiên cứu này** chỉ đọc tài liệu công khai, mã dự án và trợ giúp CLI với HOME trống. Không đăng nhập, liệt kê dữ liệu cá nhân, gửi prompt, chạy Agent, mở Hub, bật Remote hay kết nối vào server đang chạy.

## G1 và G2 · Agent và phạm vi quyền

Google mô tả [ACP cho client tùy chỉnh](https://antigravity.google/docs/ide/extensions/acp/) với các lựa chọn chế độ, công cụ, tệp và quyết định phê duyệt. [Quyền CLI](https://antigravity.google/docs/permissions/) có thể cho phép hoặc từ chối trước khi Island nhận yêu cầu. [Workspace trust](https://antigravity.google/docs/workspace-trust/) của App và bước tin cậy khi khởi động CLI là hai cơ chế riêng. Không tự chấp thuận thư mục, hook hoặc plugin. Đọc quyền hiệu lực từ cơ chế được hỗ trợ, không tuyên bố đã kế thừa đầy đủ quyền của App nếu mới chỉ biết đường dẫn.

| Điểm trong Island | Hiện trạng và ảnh hưởng |
| --- | --- |
| [sandbox.go](../../../island-ai/internal/sandbox/sandbox.go) và [settings.go](../../../island-ai/internal/worker/settings.go) | Dùng thư mục riêng và vùng làm việc trống, khóa thao tác tệp, lệnh và URL. Giữ đường này cho các chat cũ. |
| [client.go](../../../island-ai/internal/acp/client.go) | Khi khởi tạo chỉ giải mã một phần khả năng phiên. Thư mục gửi khi tạo hoặc mở lại là `/workspace`. Sự kiện đến sau lượt và nội dung phát lại có thể bị bỏ. Cần kiểm chứng việc nhận lại lịch sử và đối chiếu đích trước khi gửi. |
| [turn.go](../../../island-ai/internal/acp/turn.go) | Luồng duyệt hiện phục vụ thử nghiệm. Không thể dựa vào tiêu đề hiển thị để cho phép lệnh. Phải ràng buộc đúng phiên, lượt, thao tác và lựa chọn được agy cấp. |
| [Lịch sử và dữ liệu riêng](../../island-ai/privacy.md) | Kho CLI cách ly của Island khác kho CLI thông thường. Không giả định có thể dùng ID bên này để mở bên kia. Không tự chuyển kho, sao chép lịch sử hoặc mở rộng quyền chat cũ. |

**Đề xuất** — Tận dụng ACP chính thức cho Agent nếu kiểm chứng được các quyền cần thiết. Đường chạy Agent phải tách biệt khỏi phiên cách ly. Đừng mặc định phải kết nối API của CLI Server. Mở ứng dụng đồ họa còn phụ thuộc phiên desktop. Cập nhật phần mềm có thể cần quyền hệ điều hành. Chưa cam kết hai khả năng này chỉ từ việc chạy được lệnh.

## G3–G5 · Project và hội thoại

| Thao tác | Căn cứ chính thức | Quyết định cho Island |
| --- | --- | --- |
| Chọn Project có sẵn | [CLI Reference](https://antigravity.google/docs/cli/reference/) có `--project` theo ID hoặc tên. | Ưu tiên ID. Chưa chứng minh ACP chấp nhận cờ này. Không đoán đích bằng tên. |
| Tạo Project | [Projects](https://antigravity.google/docs/projects/?tab=cli) có `--new-project`. [CLI Reference](https://antigravity.google/docs/cli/reference/) mô tả `/projects` trong CLI. | Kiểm chứng cách tạo và nhận ID qua giao diện được hỗ trợ. Island chỉ ghi nhớ Project đã được chọn hoặc tạo thành công. |
| No Project | [Projects](https://antigravity.google/docs/projects/?tab=cli) ghi CLI dùng `default-cli-project` khi không truyền cờ. | Phải xác minh thư mục, chính sách và khả năng truy cập ngoài thư mục trước khi gọi là No Project. Không tự lấy thư mục của dịch vụ. |
| Chọn thư mục đơn hoặc nhiều thư mục | [ACP](https://antigravity.google/docs/ide/extensions/acp/) hỗ trợ thư mục làm việc và thư mục bổ sung. | Có thể nghiên cứu mục **Thư mục làm việc** riêng. Chỉ hiển thị tên Project khi CLI xác nhận ID tương ứng. Không tự thêm thư mục từ danh sách `@`. |
| Liệt kê phiên CLI | [ACP của Google](https://antigravity.google/docs/ide/extensions/acp/) và [quy định session/list của ACP v1](https://agentclientprotocol.com/protocol/v1/session-list) giới hạn khả năng theo server. | Chỉ yêu cầu khi máy chủ công bố hỗ trợ. Bộ lọc thư mục không chứng minh Project ID. Kể cả không có chat nào, Project vẫn có thể tồn tại. |
| Tải và nối lại phiên CLI | [ACP của Google](https://antigravity.google/docs/ide/extensions/acp/) phân biệt tải lịch sử và tiếp tục phiên mà không phát lại lịch sử. | Kiểm tra đúng ID, thư mục, thứ tự tin và quyền sau khi nối lại. Không tự mở cuộc mới nếu bị mất phiên. |
| Fork | [ACP](https://antigravity.google/docs/ide/extensions/acp/) hỗ trợ `session/fork`. [CLI Projects](https://antigravity.google/docs/projects/?tab=cli) có `/fork <project_id>`. | Tách ca Fork trong cùng phạm vi và Fork sang Project khác. Chỉ bật chuyển Project khi xác minh được ID mới, đích, quyền và dữ liệu được mang theo. |

## G6 · Remote Control

[Google Remote Control](https://antigravity.google/docs/remote-control/?tab=cli) xác nhận phiên terminal tương tác có thể bật Remote lúc khởi động hoặc giữa phiên. Web và terminal có thể cùng theo dõi và trả lời yêu cầu duyệt. Liên kết mở đúng cuộc không tự chứng minh người nhận bị giới hạn trong cuộc đó.

| Đường kết nối | Kết luận |
| --- | --- |
| `agy --remote-control` hoặc `/remote-control on` trong CLI tương tác | Có hỗ trợ chính thức. Phải đo xem có cách được hỗ trợ để nối lại đúng cuộc thử do Island tạo và nhận tin trả về trong cùng cuộc. Việc mở CLI riêng chưa đáp ứng yêu cầu điều khiển trong Island. |
| `agy remote-control start` | Dịch vụ nền có phạm vi máy. [Agent View](https://antigravity.google/docs/cli/agent-view/) mô tả việc dùng máy chủ chung. Không bật hoặc dừng daemon của người dùng để mô phỏng quyền theo cuộc. |
| [Web UI với --hub](https://antigravity.google/docs/cli/hub/) | Có thể kết hợp với Remote Control. Danh sách cờ tương thích không có `--project` và `--conversation`. URL khởi động có bí mật phiên, không lấy hoặc chuyển thành QR. Không dùng Hub làm API cho Island. |
| [ACP](https://antigravity.google/docs/ide/extensions/acp/) và [chế độ không giao diện](https://antigravity.google/docs/cli/headless/) | Chưa thấy tài liệu cho thao tác bật/tắt Remote trên ID ACP và nhận liên kết có thể chia sẻ bằng client. Chế độ không giao diện có thể từ chối yêu cầu duyệt mà vẫn trả mã thoát 0. Không thay thế bằng luồng này. |

## Bằng chứng cục bộ và thứ tự kiểm chứng tiếp theo

Qua `agy --version`, `agy --help` và trợ giúp của `acp`, `conversations`, `conversations list`, `remote-control`, `server` đã xác nhận các cờ Project và Remote ở CLI chính. Trợ giúp ACP công bố `--add-dir` và `--process-per-session`, không liệt kê cờ Project hoặc Remote tương ứng. Trợ giúp danh sách hội thoại có tùy chọn giới hạn và sắp xếp. Không chạy lệnh liệt kê dữ liệu thật.

1. **Ngoại tuyến** — Trong cây riêng, dùng dữ liệu tổng hợp để kiểm tra cách Island xử lý khả năng thiếu, lỗi quyền, nhầm thư mục và việc không tự gửi lại. Neon viết test, review mã của Helium và phân tích lỗi. Helium triển khai và chạy test. Astra điều phối, review và nghiệm thu độc lập.
2. **Agent** — Sau khi qua G0, kiểm chứng bằng tệp mẫu và lệnh vô hại trong máy ảo. Đối chiếu cho phép, hỏi, từ chối và dừng. Không dùng thư mục cá nhân hay lệnh cập nhật hệ thống. Mọi lượt gửi Gemini thật cần xin phép riêng.
3. **Project** — Dùng ID CLI của Project A và tạo Project B trùng tên trong môi trường thử. Chỉ lưu ID khi đã xác minh. Mở lại từng Project và kiểm tra đúng thư mục, quyền và lịch sử đã chọn. Nếu chỉ có đường dẫn thì dừng ở khả năng thư mục làm việc.
4. **Remote** — Chỉ khi có căn cứ chính thức cho cùng phiên và được phép kết nối, dùng một cuộc thử, một cuộc đối chứng và một thiết bị đủ điều kiện. Đối chiếu từng tin theo hai hướng, thử đóng popup, phê duyệt một lần và thu hồi liên kết. Không chạy đồng thời hai phiên agy để giả lập đồng bộ.
5. **Báo cáo** — Ghi môi trường, phiên bản, nguồn, kết quả thật và giới hạn cho từng cổng. Chỉ đánh dấu đạt khi có đủ bằng chứng. Chưa có cổng tích hợp trực tiếp nào được đánh dấu đạt ở lượt nghiên cứu này.

## Bổ sung kiểm chứng ngày 27/12/2026

**Đã đo ngoại tuyến** trên Linux với agy 1.6.4 nguyên bản. Dùng đúng yêu cầu `initialize` có sẵn trong `island-ai/tests/acp_test.go` với ACP v1 trong bubblewrap, cách ly mạng, thư mục tạm rỗng, không gắn tài khoản, KWallet hay D-Bus. Không gửi `session/new`, lời nhắc hay yêu cầu cấp quyền. Không truy vấn lịch sử. Máy chủ trả về `loadSession: true` và các đối tượng `resume`, `close`, `load`, `list`, `additionalDirectories`, `fork` trong `sessionCapabilities`. Không có cờ công khai cho chọn Project theo ID hoặc bật Remote tại đó.

| G0 theo thao tác | Kết quả và giới hạn |
| --- | --- |
| Khởi tạo và đọc khả năng | Đã xác minh phản hồi thật khi không dùng tài khoản. [ACP](https://antigravity.google/docs/ide/extensions/acp/) xác nhận các thao tác phiên, còn [ACP v1](https://agentclientprotocol.com/protocol/v1/session-list) yêu cầu kiểm tra khả năng trước khi gọi. Chỉ xử lý khả năng thực sự được công bố. |
| Mở, nối, liệt kê và Fork | Có căn cứ kiểm thử ngoại tuyến bằng dữ liệu tổng hợp. Phản hồi khởi tạo không chứng minh tài khoản sử dụng được, không xác minh phạm vi dữ liệu, quyền hay Fork sang Project khác. |
| Quyền Agent | Có căn cứ cho yêu cầu duyệt và sự kiện công cụ trong giao thức chính thức. Giữ nguyên Isolated Chat. Chưa cho phép mở tác vụ trên máy chính, cấp quyền, đọc kho phiên hay gửi lời nhắc thật. |
| Project ID và Remote theo phiên | Chưa xác minh có giao diện để điều khiển từ ACP. Không kích hoạt kết nối. CLI tương tác có chức năng riêng. |
| Thiết bị và tài khoản | Chưa thử trực tuyến. Trước thử nghiệm cần xác nhận quyền sử dụng, tín dụng tắt và xin phép theo từng thao tác đã quy định. |

**Kiểm tra nền** — Trên mã gốc `935ced9`, các gói `internal/acp`, `internal/history`, `internal/pref` đã qua kiểm tra với bộ phát hiện tranh chấp dữ liệu. Việc chuẩn bị đĩa công cụ cho kịch bản máy ảo desktop edit và queue đã thành công. Đây chưa phải kết quả chạy các kịch bản đó.

**Phạm vi thư mục · 27/12/2026** — Đối chiếu [Google ACP](https://antigravity.google/docs/ide/extensions/acp/) và [thiết lập phiên ACP v1](https://agentclientprotocol.com/protocol/v1/session-setup). Khi mở lại từ thư mục khác, lệnh có thể chạy ở đích khác. Phải giữ cố định thư mục chính và gửi lại các thư mục bổ sung khi tải hoặc nối phiên. Chỉ gửi danh sách bổ sung khi máy chủ công bố khả năng tương ứng. Cho phép kiểm tra giao thức ngoại tuyến trên dữ liệu giả. Chưa có căn cứ để suy ra Project ID, quyền hay tài khoản từ đường dẫn. Phiên cách ly tiếp tục chỉ dùng thư mục trống.

**G0 cho định tuyến · 27/12/2026** — Đối chiếu lại [đăng nhập ACP](https://antigravity.google/docs/ide/extensions/acp/), [tín dụng CLI](https://antigravity.google/docs/settings/?tab=cli), [Project](https://antigravity.google/docs/projects/?tab=cli), [Remote Control](https://antigravity.google/docs/remote-control/?tab=cli) và trợ giúp agy 1.6.4. Máy chủ ACP có thể dùng trạng thái đăng nhập của CLI. Chưa xác minh cách kiểm tra định danh tài khoản không chứa bí mật hoặc xác nhận trạng thái tín dụng của tài khoản khi chạy ACP. Trợ giúp riêng của lệnh ACP trên bản này không liệt kê cờ cấu hình tín dụng theo phiên, chọn Project theo ID hay Remote. Không coi mặc định của một tùy chọn là giá trị người dùng đã đặt. Đánh giá G1–G6 bằng phiên giả, giữ tắt thực thi gốc và chỉ hiển thị trạng thái đã lọc từ dịch vụ. Phiên cũ vẫn cách ly. Duyệt riêng việc thử trên hồ sơ được phép trước khi chạy thực tế.

**G2 về duyệt công cụ · 27/12/2026** — [Google ACP](https://antigravity.google/docs/ide/extensions/acp/) quy định agy áp dụng các luật cho phép và từ chối trước khi cần hỏi. Theo [ACP v1 về công cụ](https://agentclientprotocol.com/protocol/v1/tool-calls), một thông báo cập nhật công cụ có thể chỉ chứa các thay đổi. Phải giữ đúng ID của công cụ, yêu cầu và phiên. Câu trả lời khi duyệt phải chọn đúng mã lựa chọn do máy chủ gửi. Khi hủy lượt, trả trạng thái hủy. Không dựng tùy chọn mới hoặc suy diễn chính sách từ nội dung văn bản. Giai đoạn này chỉ thử ngoại tuyến. Chưa chứng minh nội dung lệnh và diff thực tế luôn đầy đủ để duyệt, hiệu lực phê duyệt trên máy hay điều kiện tài khoản.
