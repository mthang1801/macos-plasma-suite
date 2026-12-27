# Island AI · Kế hoạch triển khai Project, Agent và Remote Control

> **Dành cho người triển khai** — Theo dõi bằng các ô bên dưới. Dùng quy trình `superpowers:executing-plans` theo từng việc. Astra điều phối, review và nghiệm thu cuối. Gemini Neon xhigh viết test, review mã của Helium và tìm nguyên nhân lỗi. Gemini Helium xhigh viết mã sản phẩm và chạy test. Mỗi lần chỉ chạy một lượt agy.

**Mục tiêu** — Chọn đúng Project, giao cho agy thực hiện công việc trên máy theo quyền gốc và tiếp tục đúng cuộc trò chuyện từ điện thoại hoặc web.

**Ưu tiên cao nhất · G0 — Tuân thủ Google Antigravity.** Áp dụng trước mọi thử nghiệm trực tiếp, khi thiết kế, triển khai và phát hành từng chức năng. Nếu chưa xác minh được cách làm được Google hỗ trợ, dừng phần đó. Việc người dùng đồng ý, tài khoản có quyền trên máy hoặc thử nghiệm thành công không thay thế điều kiện này.

**Kiến trúc** — Giữ nguyên phiên ACP cách ly. Thêm một đường kết nối riêng tới phiên Antigravity gốc qua dịch vụ Go của Island. Chỉ cung cấp chức năng đã kiểm chứng với phiên bản agy đang chạy.

**Nền tảng** — Plasma 6 Wayland, Qt Quick/QML, Go 1.27, D-Bus phiên người dùng, Antigravity CLI. Mốc khảo sát là `935ced9` và agy 1.6.4 trên Linux. Đây là kế hoạch, chưa có thay đổi sản phẩm.

**Kết quả nghiên cứu ban đầu** — [Bảng khả năng và giới hạn của agy](../specs/2026-12-27-island-ai-agy-capabilities.md). Ưu tiên kiểm chứng Agent qua ACP chính thức trong phiên riêng. Khả năng điều khiển đúng phiên ACP từ xa vẫn cần xác minh. Phạm vi chỉ gồm Project người dùng chọn hoặc tạo qua CLI, lịch sử của Island và các phiên CLI được hỗ trợ. Không lấy danh sách Project hay nhập lịch sử từ Antigravity App.

---

## Chunk 1 — Từ chọn Project đến tiếp tục công việc trên điện thoại

### G0 · Điều kiện bắt buộc cho mọi chế độ

Theo [Điều khoản Google Antigravity, mục 4–6](https://antigravity.google/terms/) và [FAQ về tích hợp bên thứ ba](https://antigravity.google/docs/faq/), Google cho phép giao diện bên thứ ba sử dụng Antigravity nguyên bản qua cơ chế được hỗ trợ, ví dụ [ACP](https://antigravity.google/docs/ide/extensions/acp/). Điều này chưa xác nhận mọi thao tác của Island đều được hỗ trợ. Với tài khoản tổ chức, đối chiếu thêm điều khoản áp dụng và chính sách quản trị. Xem cả điều kiện của mô hình được chọn nếu có.

**Quy tắc thiết kế của Island** — Để giảm rủi ro cho tài khoản, dự án chỉ dùng cơ chế tích hợp được Google công bố và hỗ trợ cho đúng mục đích. Quy tắc này thay thế phương án nghiên cứu giao diện nội bộ từng được cân nhắc.

- Giữ nguyên chương trình agy chính thức. Island hiển thị và chuyển tiếp ý định người dùng. Antigravity xử lý đăng nhập, quyền lợi tài khoản, suy luận, công cụ và phê duyệt. Không sửa hay bỏ qua runtime, không dùng nó làm dịch vụ suy luận thô cho vòng điều khiển Agent riêng.
- Không đọc, sao chép, lưu hay dùng trực tiếp token OAuth, cookie hoặc dữ liệu đăng nhập của agy. Không gọi riêng các dịch vụ mô hình bằng quyền lợi Antigravity. Không chia sẻ, gộp hay bán lại quyền sử dụng. Không lách hạn mức, hạn chế theo gói, yêu cầu xác thực, chính sách quản trị hoặc quyết định từ chối công cụ. Không dùng tín dụng trả phí theo yêu cầu của chủ dự án.
- Không dò hoặc sử dụng giao thức riêng của CLI Server, endpoint không công bố, kho phiên riêng hay giả lập client. Việc CLI có lệnh mở server, hiển thị danh sách hoặc bật Remote không tự chứng minh có API tích hợp cho Island.
- Chỉ dùng [Remote Control chính thức](https://antigravity.google/docs/remote-control/?tab=cli) với tài khoản và thiết bị đủ điều kiện. Chỉ tạo QR từ liên kết được cấp cho mục đích chia sẻ phiên khi được hỗ trợ. Không tự dựng URL, chuyển token giữa thiết bị hoặc mở kênh điều khiển thay thế.
- Khi một thao tác chưa được hỗ trợ, hiển thị lý do và hướng dẫn dùng tính năng chính thức trong Antigravity nếu có. Không tự chuyển dữ liệu, cuộc trò chuyện hoặc quyền sang một phương thức khác. Khi có cảnh báo tài khoản, dừng yêu cầu liên quan và giữ các tin chưa gửi.

### Trải nghiệm cần đạt

1. Mở **Cuộc mới**. Ngay trên ô nhập có **Máy này**, **Project** và **Remote**. Tên máy chỉ cho biết nơi chạy tác vụ. Ở cửa sổ hẹp, các nút thu về biểu tượng có tên truy cập được bằng bàn phím và trình đọc màn hình.
2. Chọn một Project đã dùng trong Island, mở Project theo ID của CLI, chọn **Tạo Project** hoặc **No Project**. Hỗ trợ Project có nhiều thư mục khi CLI cho phép. Hai Project trùng tên phải phân biệt được. Thư mục dùng gợi ý `@` hiện tại không tự trở thành Project.
3. Với **Agent**, hiển thị máy, Project, chế độ thực thi và phạm vi trước khi gửi. Kể cả với **No Project**, agy có thể sửa tệp, chạy lệnh và dùng công cụ ngoài Project nếu quyền gốc cho phép. Tên Project không xác lập ranh giới hệ thống tệp. Không tự cấp thêm quyền hay ép mọi thao tác phải hỏi.
4. Trong thư mục mẫu, người dùng yêu cầu đổi một nhãn và chạy kiểm tra. Island hiển thị tệp thay đổi, phần chênh lệch, lệnh, thư mục chạy, kết quả và trạng thái. Khi agy hỏi, người dùng có thể duyệt hoặc từ chối trên thiết bị được hỗ trợ. Khi agy tự cho phép, giao diện ghi nhận việc đã làm.
5. Bật **Remote** để tiếp tục đúng phiên từ thiết bị đã đăng nhập hợp lệ. Đóng popup, phản hồi từ điện thoại, mở lại Island và thấy tin cùng kết quả đúng một lần. Tắt Remote phải ngắt quyền truy cập của kết nối đó. Tắt Remote và dừng tác vụ là hai thao tác riêng.
6. **Lịch sử** mặc định theo Project và có **Tất cả** cho các cuộc của Island và phiên CLI được hỗ trợ. Sau khi gửi tin đầu, đổi Project bằng **Tạo nhánh hội thoại** (Fork). Xác nhận nguồn, đích và dữ liệu được kế thừa trước khi tạo. Cuộc gốc giữ nguyên.

### Các quyết định đã chốt

| Chế độ | Quyền và dữ liệu | Remote |
| --- | --- | --- |
| Agent trong Project | Dùng đúng ID, thư mục, công cụ, quy tắc và chế độ của Project gốc. | Có khi kiểm chứng được phạm vi phiên. |
| Agent · No Project | Ưu tiên cho cuộc mới không chọn Project khi khả thi. Theo quyền agy gốc của tài khoản trên máy, kể cả ngoài thư mục đang mở. Phải xác minh ngữ nghĩa của Project mặc định của CLI. | Cùng điều kiện với Project. |
| Isolated Chat | Giữ ACP, thư mục trống, công cụ bị khóa và tệp do người dùng đính kèm. Chat cũ luôn giữ chế độ cũ. | Tắt. Không tự chuyển chat hoặc lịch sử sang Agent. |

- Remote mặc định **tắt**. Thiết lập chung áp dụng cho cuộc mới có hỗ trợ. Từng cuộc có thể chọn theo mặc định, bật hoặc tắt. Thay đổi mặc định không tự công khai cuộc cũ.
- Chỉ triển khai từng khả năng đã qua G0. Các tính năng còn lại trong kế hoạch là mục tiêu cần kiểm chứng.
- Phạm vi là **điều khiển phiên agy đang chạy trên máy này**. Không triển khai điều khiển màn hình, chọn máy chủ khác, tự tạo dịch vụ web hay chuyển công việc lên Remote Agents của đám mây.

### Bằng chứng và đánh giá khả thi

| Hạng mục | Điều đã kiểm tra | Đánh giá |
| --- | --- | --- |
| Giao diện, bộ lọc và chọn thư mục | [TrialChat.qml](../../../island-ai/ui/TrialChat.qml) có ô nhập, menu và hộp chọn thư mục. [folders.go](../../../island-ai/internal/folders/folders.go) chỉ quản lý tìm tệp cho `@`. | Cao cho giao diện. Có thể hiển thị các Project đã chọn trong Island theo tài khoản và máy. |
| Agent thực thi trên máy | [sandbox.go](../../../island-ai/internal/sandbox/sandbox.go) tạo `/workspace` trống. [settings.go](../../../island-ai/internal/worker/settings.go) từ chối thao tác tệp và lệnh. [Bản ban đầu](../../island-ai/tools.md) chỉ mô phỏng Ask Review và Auto. | Có cơ sở với phiên gốc. Phải kiểm chứng quyền, trả lời yêu cầu duyệt và hủy từ Island. |
| Project và Fork | CLI chính có `--project`, `--new-project`, `--conversation`. [Projects](https://antigravity.google/docs/projects/?tab=cli) mô tả `/fork` và Project mặc định. Trợ giúp `agy acp` có `--add-dir`, không liệt kê các cờ Project và Remote tương ứng. | Phải xác minh riêng thao tác chọn theo ID, tạo Project và Fork sang Project khác qua giao diện được hỗ trợ. |
| Lịch sử và nối lại phiên CLI | [client.go](../../../island-ai/internal/acp/client.go) bỏ cập nhật sau lượt và nội dung phát lại khi nối phiên. [sessions.go](../../../island-ai/internal/history/sessions.go) lưu liên hệ với ID ACP. | Cần kiểm tra phục hồi đúng phiên, đúng Project và nhận đủ tin của cùng cuộc chat khi nối lại. |
| Remote đúng phiên | [Remote Control](https://antigravity.google/docs/remote-control/?tab=cli) phân biệt phiên tương tác có liên kết trực tiếp với dịch vụ nền phạm vi máy. [Agent View](https://antigravity.google/docs/cli/agent-view/) mô tả máy chủ dùng chung. | Rủi ro cao nhất. Liên kết mở đúng chat chưa chứng minh quyền chỉ giới hạn trong chat. Không tự bật dịch vụ toàn máy. |
| Tích hợp không giao diện | [ACP](https://antigravity.google/docs/ide/extensions/acp/) có luồng yêu cầu quyền. [Headless](https://antigravity.google/docs/cli/headless/) có thể từ chối thao tác cần hỏi dù tiến trình trả mã 0. | Chưa thể chọn một chế độ chỉ vì nó trả JSON. Cần bằng chứng từ vòng đời thao tác thật. |

## 0. Kiểm chứng kỹ thuật trước khi chọn cách kết nối

**Hồ sơ bằng chứng** — Cập nhật [bảng khả năng của agy](../specs/2026-12-27-island-ai-agy-capabilities.md) trước khi triển khai từng việc. Mỗi phép thử ghi phiên bản, môi trường, thao tác, kết quả quan sát, giới hạn, thời điểm và trạng thái **đạt / không hỗ trợ / chưa đủ bằng chứng**. Chưa kết luận đạt bằng dữ liệu giả.

- [x] **Nghiên cứu tài liệu** — Đã đối chiếu điều khoản, tài liệu Google, giao thức ACP, trợ giúp CLI 1.6.4 và mã Island tại `935ced9`. Chưa kiểm tra điều kiện tài khoản hay kết nối thật.

- [ ] **0.0** Lập bảng G0 riêng cho từng thao tác, kể cả luồng ACP đang có. Ghi tài liệu chính thức, ngày đối chiếu, phiên bản, mục đích được hỗ trợ, điều kiện tài khoản, giới hạn và kết luận. Xác nhận cách xử lý quyền, đăng nhập, dữ liệu và hạn mức. Chỉ thử trực tiếp khi G0 đạt. Nếu thông tin thiếu hoặc mâu thuẫn, chỉ thử giao diện bằng dữ liệu giả và chờ Google làm rõ.
- [ ] **0.1** Dùng máy ảo, hồ sơ thử riêng, hai Project A và B trùng tên có tệp đánh dấu khác nhau, một Project nhiều thư mục và một cuộc No Project. Chuẩn bị bản sao trạng thái ban đầu. Không mở lịch sử thật. Chạy từng phiên thử lần lượt, không tác động Hub hay server của người dùng.
- [ ] **0.2** Đối chiếu `agy --version`, `agy --help`, `agy acp --help`, `agy server --help`, `agy conversations list --help`, `agy remote-control --help` và tài liệu. Phân biệt thao tác chỉ có trong terminal với thao tác có thể điều khiển, lấy sự kiện và hủy từ dịch vụ Go. Xác định cách giữ tắt tín dụng trả phí trước mọi thử nghiệm có mô hình.
- [ ] **0.3** Thử lần lượt các khả năng bên dưới qua giao diện chính thức, ưu tiên phiên gốc cho Agent. Ghi đường kết nối nào đáp ứng đồng thời các khả năng trên **cùng một phiên**. Đối chiếu với agy chạy trực tiếp trong cùng cấu hình thử.
- [ ] **0.4** Với từng khả năng bị thiếu, ghi chính xác phần không được hỗ trợ và vô hiệu hóa phần đó. Nếu chỉ xác minh được việc mở Project theo ID, chỉ bật thao tác đó. Không tự động thao tác màn hình hoặc phân tích giao diện terminal để thay cho API.
- [ ] **0.5** Báo cáo phần đạt, phần bị chặn và chi phí bảo trì trước khi giao triển khai. Nếu chưa có đường kết nối bảo toàn quyền Agent, giữ Isolated Chat và chỉ tiếp tục các phần độc lập. Không lấy kết quả của hai phiên khác nhau để kết luận hỗ trợ trọn luồng.

| Cổng | Phép thử và điều kiện đạt | Khi không đạt |
| --- | --- | --- |
| G0 · Tuân thủ | Có bằng chứng hỗ trợ chính thức cho đúng thao tác và ngữ cảnh, thỏa điều khoản tài khoản và điều kiện dự án. Kiểm tra lại khi điều khoản, phiên bản, tài khoản hoặc chính sách thay đổi. | Chặn thao tác trước khi gọi agy. Không gửi lại tự động, không tìm đường vòng. |
| G1 · Phiên | Tạo, gửi, ngắt kết nối, nối lại bằng ID gốc, dừng đúng lượt. Kiểm tra riêng No Project sau khi vừa mở A, đóng rồi mở lại và đổi tài khoản. Đối chiếu thư mục làm việc và quyền thực tế của Project mặc định CLI. | Không gửi ở chế độ gốc nếu không xác định được đích. Nếu No Project thừa hưởng A, khóa lựa chọn này kể cả khi đang là mặc định. |
| G2 · Quyền Agent | Đối chiếu các trường hợp cho phép, hỏi, cấm và thao tác ngoài Project với [Permissions](https://antigravity.google/docs/permissions/) và [Execution modes](https://antigravity.google/docs/cli/modes/). Kiểm tra cả tệp thực tế, đầu ra lệnh và mã thoát. Thử công cụ được bật và bị cấm. | Tắt thực thi ở cấu hình không bảo toàn quyền hoặc không chuyển tiếp được yêu cầu duyệt. |
| G3 · Project | Mở A theo ID và tạo B bằng cơ chế CLI được hỗ trợ. Xác minh ID, thư mục và quyền. Mở lại đúng A khi B trùng tên. Kiểm tra Project nhiều thư mục và No Project. | Xét riêng khả năng tạo và chọn. Không thay Project bằng đường dẫn trùng tên. |
| G4 · Lịch sử và nối phiên | Mở lại hội thoại Island hoặc CLI theo đúng ID, lọc đúng Project. Mất kết nối rồi nối lại vẫn đủ tin, đúng thứ tự và không lặp. | Giữ bản nháp và chặn gửi nếu chưa xác định được phiên. Kiểm tra việc tiếp tục cùng phiên từ web và điện thoại tại G6. |
| G5 · Fork | Fork A sang B trả ID mới có ngữ cảnh đúng như thông báo xác nhận. Tin gốc không đổi. Xác minh rõ tệp, công cụ và lịch sử nào đi theo. | Khóa Fork nếu không biết dữ liệu sẽ chuyển. Vẫn cho mở cuộc trống mới. |
| G6 · Remote | Bật sau tin đầu, lấy liên kết đúng phiên, kiểm tra phạm vi truy cập bằng một chat đối chứng. Điện thoại gửi tiếp, Island nhận lại. Tắt và kiểm tra trên cả kết nối đang mở lẫn liên kết cũ. Thử khi máy đã có daemon độc lập. | Nếu chỉ có quyền toàn máy hoặc liên kết không thu hồi được ở phạm vi đã hứa, khóa điều khiển từng chat và báo rõ. Không bật hay dừng daemon dùng chung. |

**Cách thử có kiểm soát** — Dùng dữ liệu giả và phép thử ngoại tuyến trước. Xin phép riêng trước mỗi lần gửi thật tới Gemini, cài lên máy người dùng, khởi động lại Plasma, kết nối Remote thật, push hoặc merge. Không dùng tín dụng trả phí. Nếu chưa có thiết bị hay phê duyệt, ghi rõ cổng chưa xác minh. Chỉ dọn dữ liệu do đợt thử tạo ra.

## 1. Lộ trình phát triển theo TDD

Mọi đường dẫn `internal/`, `cmd/`, `tests/`, `ui/` dưới đây tính từ `island-ai/`. Tên tệp Go đứng riêng trong danh sách tích hợp thuộc `island-ai/internal/broker/`. Các tệp mới là đề xuất phân công. Chốt loại kết nối cụ thể từ bằng chứng giai đoạn 0. Không định nghĩa trước API chưa được xác nhận của Google.

**Mỗi việc là một brief riêng**. Neon viết ca hồi quy, chạy và ghi nguyên nhân trượt. Sau khi Astra xác nhận, Helium sửa mã và chạy lại trên cùng bộ test. Neon review kết quả, tìm nguyên nhân lỗi còn lại và bổ sung test nếu cần. Astra đọc toàn bộ diff, chạy lại ca mới và ca lân cận, thử bỏ từng thay đổi trên bản sao để ít nhất ba ca mới trượt đúng nguyên nhân. Lưu diff và báo cáo trước khi chuyển việc. Không để hai tác nhân ghi cùng thư mục.

**Thứ tự ưu tiên** — Sau bước 0, làm 1–3 để chứng minh Agent có thể thực hiện việc trên máy từ Island. Làm 4–6 để quản lý ngữ cảnh. Làm 7–8 để tiếp tục từ thiết bị khác. Việc 9 kiểm tra toàn bộ trước phát hành. Khả năng bị chặn ở một cổng không ngăn kiểm tra phần độc lập bằng dữ liệu giả.

**Trước mỗi brief** — Đối chiếu lại tài liệu chính thức cho thao tác cụ thể và phiên bản đích. Nêu rõ điều kiện G0, phần nào chỉ được mô phỏng và bằng chứng còn thiếu. Không giao xây dựng hoặc thử kết nối thật cho phần chưa có cơ chế được hỗ trợ. G3 kiểm tra Project có ID riêng với thư mục làm việc. G4 kiểm tra lịch sử Island và nối lại phiên CLI. G6 kiểm tra điều khiển đúng cuộc chat đang mở trong Island.

### Việc 1 · Định tuyến và cách ly hai chế độ

**Tệp** — Thêm `internal/native/capabilities.go`, `internal/native/session.go`, `internal/broker/backend.go` và các tệp `_test.go` cùng tên. Nối với `cmd/island-ai/serve.go`, `internal/broker/broker.go`, `desktop.go`, `supervisor.go`, `panel.go` và `internal/pref/pref.go`.

- [ ] Viết ca trượt cho phiên bản lạ, helper cũ, người gọi D-Bus không hợp lệ, đổi tài khoản, phản hồi muộn và chat ACP cũ. Bảo đảm cơ chế kiểm tra chủ sở hữu trong `internal/broker/compose.go` vẫn áp dụng cho mọi hành động mới.
- [ ] Dùng dịch vụ Go làm điểm duy nhất kết nối agy. QML chỉ yêu cầu thao tác có kiểu và nhận trạng thái đã lọc. Không tạo đầu vào thực thi shell tùy ý. Mỗi chức năng có trạng thái hỗ trợ và lý do bị khóa riêng. Khi không nhận ra phiên bản, tắt phần phụ thuộc giao diện chưa xác minh.
- [ ] Ràng buộc phiên theo nguồn, định danh tài khoản không chứa bí mật, máy, Project, hội thoại và thế hệ kết nối. Cố định đích trước lần gửi đầu, kể cả khi đang đợi ID gốc. Không đổi đích vì lọc lịch sử hay chuyển tab.
- [ ] Kiểm tra G1. Thử mất kết nối trước và sau khi gửi. Không tự gửi lại khi chưa biết agy đã nhận hay chưa. Giữ nguyên `internal/sandbox/`, `internal/worker/settings.go` và dữ liệu ACP. Không cấp thêm quyền cho dịch vụ hệ thống.

### Việc 2 · Agent thực thi và xử lý yêu cầu duyệt

**Tệp** — Thêm `internal/native/actions.go`, `internal/broker/actions.go` và các tệp `actions_test.go` tương ứng. Cập nhật `internal/broker/compose.go`, `queue.go`, `history.go`, `panel.go` và `supervisor.go`.

- [ ] Dựng ba tình huống trên dữ liệu mẫu. Một thao tác được tự cho phép. Một thao tác chờ duyệt. Một thao tác bị cấm. Bao gồm sửa tệp, tạo tệp, chạy kiểm tra, mở công cụ được cấu hình và truy cập ngoài Project trong No Project. Kiểm tra cả lệnh thất bại, tác vụ bị hủy và không có mã thoát.
- [ ] Gửi mục tiêu của người dùng tới phiên gốc để agy chọn và thi hành công cụ. Phản ánh đúng quyền hiện hành, kể cả các ràng buộc tổ chức. Không mô phỏng bộ suy luận quyền, không dùng cờ bỏ qua quyền, không ghi lại cấu hình toàn cục. Nếu không đọc được chế độ, ghi rõ chưa xác định và chặn hành động cần thông tin đó.
- [ ] Mỗi yêu cầu duyệt gắn với phiên, lượt, mã thao tác và mã yêu cầu của agy. Chỉ chuyển lựa chọn được agy cung cấp. Nếu nội dung lệnh, đường dẫn hoặc bản sửa đổi khác đi thì quyết định cũ hết hiệu lực. Từ chối phản hồi đến muộn, sai tài khoản hoặc đã được thiết bị khác giải quyết.
- [ ] Khi chờ duyệt, giữ hàng đợi. Không tự duyệt khi popup đóng, hết thời gian hay mất kết nối. Dừng tác vụ phải gửi yêu cầu hủy đúng lượt, chờ xác nhận, đối chiếu phần đã thực hiện và giữ tin chưa gửi. Không hứa tự hoàn tác thay đổi đã ghi.
- [ ] Qua G2 bằng so sánh với phiên agy đối chứng. Khi chính sách từ chối, tệp mẫu phải nguyên vẹn, lệnh bị cấm không chạy và trạng thái không được báo thành công.

### Việc 3 · Trải nghiệm giao việc trực tiếp trên Island

**Tệp** — Thêm `ui/AiAgentActivity.qml`, `ui/AiAgentApproval.qml`, `ui/tst_AgentActivity.qml`, `ui/tst_AgentApproval.qml`. Tích hợp `ui/AgentPanel.qml`, `ui/TrialChat.qml`, `ui/AiTheme.qml` và `ui/files.txt`. Chỉ đưa tệp chạy thật vào danh sách cài đặt.

- [ ] Kiểm tra trạng thái bằng chuỗi sự kiện mẫu từ lúc gửi tới lúc hoàn tất. Tách **Đang suy luận…**, **Đang dùng công cụ**, **Chờ duyệt**, **Đang dừng**, **Đã dừng**, **Bị từ chối**, **Thất bại** và **Đã xong**. Không ghi đè nội dung trả lời khi công cụ phát sự kiện.
- [ ] Cho chọn **Agent · No Project** hoặc **Isolated Chat** trong cuộc mới trước khi có bộ chọn Project ở việc 4. Chỉ mặc định chọn Agent khi G0 và phần No Project của G1 và G2 đã đạt. Nếu mất hỗ trợ, giữ bản nháp và yêu cầu chọn lại trước khi gửi.
- [ ] Hiện thẻ tác vụ thu gọn, mở chi tiết theo nhu cầu. Hiển thị đường dẫn và diff trước khi duyệt nếu agy cung cấp, cùng thư mục chạy, câu lệnh, đầu ra và mã thoát khi có. Làm rõ thông tin bị thiếu hoặc cắt bớt. Không cho duyệt mù khi thiếu dữ liệu cần thiết để nhận diện hành động.
- [ ] Chỉ hiện các lựa chọn duyệt hợp lệ của agy. Khóa nút ngay sau một lần bấm, không dùng Enter đang soạn tiếng Việt để duyệt. Nếu quyền đã được agy tự cấp, hiển thị hành động đã xảy ra. Trong Isolated Chat, ghi rõ công cụ bị khóa. Bỏ lựa chọn Auto gây hiểu nhầm khi không có tác dụng.
- [ ] Chạy kịch bản đổi nhãn và chạy kiểm tra lần lượt ở chế độ hỏi, cho phép và cấm. Đóng và mở popup khi đang chờ. Hộp duyệt đúng thao tác phải còn hoặc phản ánh quyết định mới. Chỉ mở Agent thật khi G1 và G2 cùng đạt trên đường kết nối đó.

### Việc 4 · Chọn Project và No Project

**Tệp** — Thêm `internal/native/projects.go`, `internal/broker/projects.go` cùng các tệp kiểm tra tương ứng, `ui/AiScopeBar.qml`, `ui/AiProjectPicker.qml`, `ui/tst_ProjectPicker.qml`. Nối với `ui/TrialChat.qml`, `ui/AiHeader.qml`, `ui/files.txt` và `internal/broker/history.go`.

- [ ] Kiểm tra Project trùng tên, nhiều thư mục, ID không còn hợp lệ, mất quyền, danh sách gần đây rỗng và lỗi mở. Kiểm tra No Project không tự lấy thư mục chứa dịch vụ hoặc Project gần nhất của CLI.
- [ ] Mở popup ngay, cho tìm trong các Project đã chọn trên máy theo tài khoản, mở bằng ID, **Tạo Project**, **No Project** và **Isolated Chat**. Chỉ ghi nhớ Project sau khi CLI xác nhận ID. Kiểm tra lại đích và quyền khi mở. Không suy ra ID từ tên hay tự tải thư mục lên mạng.
- [ ] Cho đổi lựa chọn trước tin đầu. Khi có bản nháp hoặc tệp đính kèm, giữ chúng theo đích ban đầu và chỉ chuyển khi người dùng xác nhận rõ. Không để `@` của A tự gửi vào B. Sau tin đầu, chuyển sang luồng Fork ở việc 6.
- [ ] Kiểm tra G3, rộng 366 và 600, cao tối thiểu theo tab và 800, sáng/tối, tỉ lệ 1×, 1,25× và 1,5×. Tên dài không che nút gửi, micro hoặc nút dừng. Thu nhỏ vẫn xem được phạm vi đầy đủ trước khi gửi. Không thay đổi kích thước chung đã lưu của Island.

### Việc 5 · Lịch sử Island và nối lại phiên CLI

**Tệp** — Thêm `internal/native/resume.go`, `internal/history/native_index.go` cùng các tệp kiểm tra tương ứng và `ui/tst_NativeHistory.qml`. Nối với `internal/broker/history.go`, `panel.go`, `queue.go`, `ui/AiHistory.qml`, `ui/AiHistoryBar.qml`, `ui/AiHistoryRow.qml` và `ui/TrialChat.qml`.

- [ ] Mô phỏng tin và sự kiện trùng, đảo thứ tự, mất kết nối, cập nhật khi Island đóng, hai tin giống hệt nhau nhưng khác ID và hai tài khoản có ID trùng. Dùng định danh gốc và phiên bản dữ liệu, không gộp bằng nội dung hay thời gian.
- [ ] Lưu chỉ mục tối thiểu cho phiên CLI theo tài khoản và máy. Phân trang và đọc chi tiết theo yêu cầu qua giao diện chính thức. Khi nối lại, chỉ bù các sự kiện còn thiếu của đúng phiên. Giữ riêng lịch sử cách ly hiện có.
- [ ] Lọc theo Project, có **Tất cả** và nhãn nguồn cho các cuộc Island và CLI được hỗ trợ. Lọc không đổi đích gửi. Giữ thao tác quản lý lịch sử hiện có cho chat Island. Chỉ mở lại phiên CLI khi xác minh được ID và phạm vi quyền.
- [ ] Một lượt hoạt động trên một chat. Dừng tự gửi hàng đợi khi phía khác đã gửi hoặc sửa ngữ cảnh. Khi chưa xác định được lượt nào thắng, giữ bản nháp và đối chiếu trước khi cho gửi lại. Đổi tài khoản phải đóng kênh cũ và ẩn chỉ mục cũ ngay.
- [ ] Qua G4 khi đóng rồi mở lại Island và khi mất kết nối giữa lượt. Việc nhận tin mới từ điện thoại hoặc web trong cùng phiên được kiểm tra riêng ở việc 8.

### Việc 6 · Chuyển Project bằng Fork

**Tệp** — Thêm `internal/native/fork.go`, `internal/native/fork_test.go`, `ui/AiForkDialog.qml`, `ui/tst_Fork.qml`. Nối với `internal/broker/history.go`, `queue.go`, `ui/TrialChat.qml` và `ui/files.txt`.

- [ ] Trước khi Fork, nêu rõ Project nguồn, đích và phạm vi ngữ cảnh. Khi còn tác vụ, chờ duyệt, sửa tin hoặc tin chờ, yêu cầu xử lý xong trước. Không mang quyền đã duyệt, liên kết Remote hoặc hàng đợi sang cuộc mới.
- [ ] Xác nhận một lần, đợi ID mới và kiểm tra Project đích trước khi chuyển giao diện. Hủy hoặc thất bại giữ nguyên cuộc gốc. Nếu mất kết nối sau khi gửi yêu cầu, đối chiếu kết quả trước khi cho thử lại.
- [ ] Qua G5. Phải có hai cuộc độc lập và đúng chính sách của B. Không tự dán lại lịch sử hoặc sao chép tệp để giả lập Fork nếu giao diện gốc không hỗ trợ.

### Việc 7 · Remote Control theo phiên

**Tệp** — Thêm `internal/native/remote.go`, `internal/broker/remote.go` và hai tệp `remote_test.go`. Cập nhật `internal/pref/pref.go`, `internal/broker/supervisor.go`, `desktop.go`, `history.go` và `broker.go`.

- [ ] Kiểm tra mặc định tắt, thiết lập theo cuộc, bật sau tin đầu, kết nối đã có từ ngoài Island và Remote không được tài khoản cho phép. Phân biệt **mong muốn bật** với **đã có kết nối được xác nhận**. Không bật kênh trước khi biết hội thoại đích.
- [ ] Giữ định danh chủ sở hữu kết nối. Theo dõi các trạng thái tắt, đang kết nối, sẵn sàng, mất kết nối, đang ngắt và chưa xác định. Chỉ báo có thiết bị đang xem nếu nguồn thực sự cung cấp tín hiệu đó. Khi có kết nối bên ngoài, phản ánh đúng phạm vi, không tự thay đổi nó.
- [ ] Giữ phiên có Remote hoạt động qua lúc đóng popup và quá thời gian nghỉ của helper. Khi chuyển chat, vẫn cho biết phiên nào đang mở Remote và cho ngắt đúng phiên đó. Tách vòng đời của tiến trình Island tạo với server có sẵn. Không thay chế độ khởi động của máy.
- [ ] Xác minh quyền sau khi khóa máy, đăng xuất, mất mạng, dừng helper và cập nhật CLI. Khi mất xác nhận, ghi **Chưa xác định**, ngừng chia sẻ liên kết và chỉ dẫn cách kiểm tra trong agy. Không coi việc đóng giao diện là bằng chứng ngắt kết nối. Không tự bật lại sau khi người dùng đã tắt.
- [ ] Qua G6. Không dùng `agy remote-control start` thay thế nút Remote từng chat. Nếu chỉ có liên kết mở chat nhưng thiết bị vẫn truy cập được toàn máy, đưa giới hạn này về bước quyết định sản phẩm.

### Việc 8 · Giao diện Remote và xử lý xung đột

**Tệp** — Thêm `ui/AiRemotePanel.qml`, `ui/tst_RemotePanel.qml` và `internal/broker/remote_sync_test.go`. Tích hợp `ui/AiHeader.qml`, `ui/tst_HeaderMenu.qml`, `ui/AiScopeBar.qml`, `ui/AiAgentApproval.qml`, `ui/TrialChat.qml`, `ui/files.txt`, `internal/pref/pref_test.go`, `internal/history/native_index.go` và `internal/broker/queue.go`.

- [ ] Thêm **Cài đặt → Remote cho cuộc mới** trong menu bánh răng của tab AI. Mặc định tắt, lưu theo tài khoản và máy. Khi tạo cuộc, ghi nhận mặc định tại thời điểm đó. Nút **Remote** trên thanh phạm vi cho phép bật, tắt hoặc dùng lại mặc định hiện tại cho riêng cuộc này. Chỉ lưu lựa chọn, không lưu bí mật kết nối.
- [ ] Kiểm tra cuộc cũ A vẫn tắt khi đổi mặc định sang bật, cuộc mới B nhận bật, sau đó tắt riêng B và mở lại Plasma. B vẫn tắt, cuộc mới C nhận bật. Tài khoản khác và Isolated Chat không thừa hưởng lựa chọn này. Việc Fork chỉ dùng chính sách của cuộc mới sau khi nêu rõ trong hộp xác nhận.
- [ ] Hiện phạm vi, trạng thái, bật/tắt, mã QR và sao chép liên kết khi có liên kết chính thức của đúng phiên. Kiểm tra nguồn, giao thức và đích theo hợp đồng đã xác minh. Tạo QR tại máy, không gửi liên kết cho dịch vụ ngoài. Chỉ sao chép khi người dùng bấm và lưu ý lịch sử clipboard. Không lưu liên kết vào cấu hình, nhật ký, bộ nhớ đệm bền vững hay thông báo.
- [ ] Khi màn hình khóa hoặc đổi tài khoản, ẩn QR và yêu cầu duyệt tại máy. Không tự phê duyệt tác vụ. Sau khi mở khóa, đọc lại trạng thái từ nguồn trước khi hiện nút thao tác.
- [ ] Thử hai thiết bị trả lời cùng một yêu cầu, một thiết bị hủy trong lúc thiết bị kia duyệt, gửi tin khi có hàng đợi và nhận sự kiện cũ sau khi đổi Project. Chỉ quyết định được agy chấp nhận mới có hiệu lực. Không chạy lệnh lần hai, không đưa tin vào chat khác, không kích hoạt nút duyệt cũ.
- [ ] Đối chiếu G0–G6 trên cùng phiên. Nếu một thiết bị chỉ hỗ trợ xem, giao diện nêu rõ giới hạn của thiết bị đó. Chưa đánh dấu hoàn tất yêu cầu tiếp tục chat từ xa nếu chỉ theo dõi được.

### Việc 9 · Kiểm tra, đóng gói và khôi phục

**Tệp** — `island-ai/ui/files.txt`, `island-ai/test-offline.sh`, `island-ai/tests/setup_test.sh`, `island-ai/tests/agyvm/kde/installed/`, `scripts/setup-island-ai.sh`, `docs/island-ai/{README,tools,history,privacy}.md`, `README.md` và `README.vi.md`. Chỉ sửa script khi có ca kiểm tra chứng minh cần đổi.

- [ ] Thêm ca nâng cấp từ `935ced9`, không có agy tương thích, helper và tab khác phiên bản, gỡ rồi cài lại, quay về ACP. Tắt tích hợp gốc phải giữ lịch sử cũ và không sửa Project, lịch sử gốc hay daemon có sẵn.
- [ ] Đo mở tab AI và gõ phím với nhiều Project đã dùng, mất mạng và tác vụ dài. So sánh trên cùng cấu hình với `935ced9`, tối thiểu 20 lần mở lần đầu và 20 lần mở lại, báo trung vị và p95. Cho hiển thị giao diện trước khi gọi agy. Không để việc kiểm tra ID Project hoặc kết nối Remote chặn ô nhập.
- [ ] Thử lệnh dài trong VM, đo CPU, RAM, số tiến trình và kích thước đầu ra. [Unit hiện tại](../../../island-ai/dist/macos-island-ai.service) giới hạn RAM 1 GiB và CPU 50%. Kiểm tra tác vụ con bị giới hạn, log quá dài, helper bị dừng, tiến trình còn sống và trạng thái nối lại. Không tự gỡ giới hạn hệ thống.
- [ ] Chạy ma trận dưới đây. Với Agent gốc, ghi rõ trạng thái của sửa tin, hàng đợi, tệp, giọng nói, model, bảng và liên kết. Với Isolated Chat, mọi chức năng cũ phải tiếp tục đạt. Không chuyển yêu cầu từ chế độ này sang chế độ kia để che lỗi.
- [ ] Cập nhật tài liệu theo tính năng đã xác minh, bao gồm phân biệt quyền máy với phạm vi Project, trạng thái Auto thật, phạm vi lịch sử và cách tắt truy cập. Phát hành theo từng phần sau kiểm tra, không tự cài lên máy chính.

### Ma trận kiểm tra dành cho lượt triển khai

Chạy tại cây làm việc riêng đã đối chiếu với nền được duyệt. Các lệnh `/var/tmp/island-queue/` là công cụ điều phối sẵn trên máy này và trỏ tới cây `astra`. Kiểm tra đúng cây trước khi dùng. Không tính một lần chạy bỏ qua ca hoặc thiếu gói là đạt.

| Phạm vi | Cách chạy hoặc bằng chứng | Tiêu chí |
| --- | --- | --- |
| Tuân thủ | Rà soát thủ công nguồn G0 và thử ngoại tuyến các trường hợp thiếu hỗ trợ, tài khoản không đủ điều kiện, chính sách cấm, hết hạn mức và mất quyền giữa lượt. | Không khởi tạo thao tác bị chặn, không tự đổi tài khoản hoặc phương thức, không gửi tin chờ, không lộ bí mật. Ca kiểm tra kỹ thuật không thay thế rà soát điều khoản. |
| Go theo việc | Từ `island-ai/`, chạy `go test -race -count=1 ./internal/native ./internal/broker ./internal/history ./internal/pref` sau khi tạo gói mới trong môi trường kiểm tra cách ly. | Đúng ca trượt trước sửa. Sau sửa không lỗi hoặc tranh chấp dữ liệu. |
| Go ngoại tuyến | Từ gốc kho chạy `bash island-ai/test-offline.sh`. Bổ sung gói native vào danh sách coverage khi tạo gói. | Bộ kiểm tra dùng dữ liệu giả, không có CLI thật hay mạng. |
| Giao diện | `bash /var/tmp/island-queue/qmla.sh tst_AgentActivity.qml tst_AgentApproval.qml tst_ProjectPicker.qml tst_NativeHistory.qml tst_Fork.qml tst_RemotePanel.qml` | Sau khi có các tệp tương ứng, từng tệp trả 0, không FAIL, XPASS hoặc vòng lặp binding. |
| Hồi quy | `LIMIT=600 bash /var/tmp/island-queue/qmla.sh tst_Thinking.qml tst_Queue.qml tst_History.qml tst_ComposerDraft.qml tst_Mention.qml tst_AiResizeHost.qml tst_PopupResize.qml` | Không gửi trùng, không nhầm tệp, giữ kích thước, không mất bản nháp hoặc lịch sử. |
| Bộ gõ | `STYLE=Basic bash /var/tmp/island-queue/ime.sh`, lặp với `org.kde.desktop` và `Fusion`, sau đó chạy fcitx5 + Unikey trên KWin riêng. | Enter chọn chữ không gửi tin, duyệt lệnh hoặc đổi Project. |
| Cài đặt và hệ thống | `bash island-ai/tests/setup_test.sh` trong môi trường thử. Chạy toàn bộ QML, Go trên index đã chuẩn bị và các kịch bản VM theo ORCHESTRATOR.md, tối đa 8 CPU và một VM mỗi lần. | Không lỗi, kiểm tra phục hồi được. VM đã cài phải bao gồm sửa tin, hàng đợi, Project, Agent, Fork và mất kết nối Remote. |
| Thiết bị thật | Khi có phép, đối chiếu trên web và điện thoại bằng cuộc thử có nội dung phân biệt được. Lưu kết quả đã loại thông tin nhạy cảm, không lưu mã QR hay URL. | Tin, lượt và kết quả trùng khớp. Quyết định duyệt chỉ có hiệu lực một lần. Tắt Remote được xác minh từ thiết bị bên kia. |

### Điều kiện bàn giao

- **G0 có quyền chặn mọi mốc bên dưới**. Bản phát hành phải liệt kê rõ thao tác đã đối chiếu với nguồn chính thức và thao tác còn khóa. Nếu căn cứ không còn hiệu lực, ngừng phần bị ảnh hưởng cho tới khi xác minh lại.
- **Có thể bàn giao riêng Agent · No Project** khi đã chứng minh không kế thừa nhầm Project theo G1 và qua G2 cho chính chế độ này, các ca hồi quy liên quan đạt và giao diện không hứa các tính năng chưa có. Agent trong Project cần G1, G2 và G3. Nối lại phiên CLI cần G4. Fork cần G5.
- **Có thể bàn giao Remote** khi G1, G2, G4 và G6 cùng đạt với phiên gốc. Quyền của agy khi điều khiển từ xa không được rộng hơn quyền phiên gốc và không được giả lập duyệt bằng việc gửi văn bản.
- **Hoàn tất toàn bộ** khi người dùng tạo Project trong Island, giao việc, kiểm tra diff, tiếp tục trên điện thoại và web, quay về Island, Fork sang Project khác và ngắt Remote mà cuộc gốc, phiên khác và lịch sử cách ly vẫn đúng. Báo cáo tách phần đo được, phần mô phỏng và phần chưa thử.

### Giao diện ngoại tuyến được chọn ngày 27/12/2026

- [x] Chủ máy chọn thanh **Máy này · Project · Remote** ngay trên ô nhập thay cho bộ chọn duyệt mô phỏng trên desktop. Không thêm nút Cách ly cạnh tên model. Mỗi mục mở phần giải thích ngay trong Island.
- [x] Chỉ kiểm tra bằng dữ liệu mẫu và máy ảo với agy giả. Chat cách ly luôn giữ giới hạn hiện có. Dịch vụ cũ hoặc thông tin chưa xác minh không thể mở khóa tính năng.
- [x] Kiểm tra độ rộng 366 và 600, bàn phím, bộ gõ tiếng Việt, đổi tab, hàng đợi, kích thước lưu và trường hợp dịch vụ cũ.
- [x] Đã kiểm tra ngoại tuyến các khả năng ACP, ràng buộc phiên, duyệt thao tác trên dữ liệu mẫu và thanh phạm vi của desktop. Phần thực thi và duyệt lệnh thật vẫn phụ thuộc G0–G2. Chưa mở chọn Project, nối lại phiên CLI, Fork hoặc Remote. Không đồng bộ danh sách Project và lịch sử từ App.

### Điều chỉnh sau khi thử trên desktop ngày 27/12/2026

Bản `f36f26a` chưa được chủ máy nghiệm thu. Các lựa chọn sau thay thế yêu cầu cũ về ẩn bộ chọn duyệt, chờ hết câu trả lời khi sửa và cách trình bày cặp tin cũ.

- [x] Tách **Hủy sửa**, **Dừng** và **Gửi lại**. Chỉ mở trình sửa hoặc thay đổi văn bản không làm dừng câu trả lời. Khi người dùng gửi lại trong lúc đang nhận câu trả lời, yêu cầu dừng và đợi xác nhận lượt cũ đã kết thúc trước khi gửi bản sửa đúng một lần. Không tự gửi sau khi đổi cuộc, đổi nội dung, hủy sửa hoặc mất kết nối. Giữ bước duyệt tệp và không làm mất hàng đợi.
- [x] Sau khi nhận bản sửa, hiển thị câu hỏi mới và phản hồi mới. Thu gọn câu cũ cùng phản hồi tương ứng, cho phép mở lại ngay cả sau khi tải lại lịch sử. Giữ nguyên dữ liệu đã lưu và ngữ cảnh phiên. Không thu gọn nếu bản sửa bị từ chối.
- [x] Hiện bộ chọn **Auto / Ask Review** với khóa cạnh tên model. Trong chat cách ly, không cho phép chuyển chế độ hoặc ngụ ý máy đang cấp quyền.
- [x] Chủ máy xác nhận ba nút phạm vi mở phần giải thích. Giữ khóa Project và Remote cho đến khi xác minh được thao tác trên đúng phiên Island theo các điều kiện ở trên. Không thay bằng một phiên terminal khác.
