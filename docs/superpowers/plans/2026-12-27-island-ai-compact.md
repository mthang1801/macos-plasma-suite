# Island AI khi thu gọn

Theo mục 3.1 của [thiết kế](../../specs/2026-12-16-island-ai.html) và việc 3 còn mở trong [kế hoạch](2026-12-27-island-ai-activity-approval.md). Áp dụng cho chat cách ly. Agent, Project và Remote tiếp tục khóa. Không đưa dữ liệu mẫu lên desktop.

Khi người dùng gửi và thu gọn Island, có thể nhận biết AI còn xử lý và nhấn vào nhãn để mở lại tab AI. Chỉ hiện trạng thái chung của lượt đã giao cho worker. Giữ cách thông báo hiện có khi kết thúc. Không khởi động dịch vụ, thăm dò, mở hội thoại khác hoặc gửi tin vì thu gọn. Tiếp tục dùng đường mở tab hiện có. Giữ ưu tiên các hoạt động cũ, gồm cuộc gọi, quyền riêng tư và kéo thả. Tránh đưa tên tệp, câu hỏi, tiêu đề hoặc mã phiên lên thanh hay tín hiệu.

## Thứ tự triển khai

Neon xhigh kiểm tra yêu cầu, viết test và chạy tới khi trượt đúng lý do. Astra kiểm chứng độc lập. Helium xhigh triển khai và chạy lại. Astra đọc mọi thay đổi và kiểm thử hồi quy. Neon rà soát, tái hiện và sửa lỗi nếu có. Mỗi lượt cách ly với desktop và dữ liệu thật.

- [x] Dịch vụ Go. Thêm kiểm tra trong island-ai/internal/broker/compact_test.go dùng bus riêng và worker giả. Kiểm chứng tín hiệu CompactBusyChanged trên /Chat chỉ mang một boolean. Dùng các điểm chuyển trạng thái trong history.go, compose.go và desktop.go. Không phát khi chờ gửi, dừng sau khi kết thúc, mất worker, đăng xuất hay khóa. Khi mở khóa chỉ khôi phục lượt còn chạy. Không chặn đường gửi. Chạy lại với race và kiểm tra thông báo, sửa, hủy, hàng đợi.
- [x] Giao diện. Kiểm tra AiOpener.qml với bus riêng và kiểm tra IslandCompact.qml trên cả hai kiểu mở. Chỉ nhận tín hiệu của dịch vụ, xóa trạng thái khi dịch vụ biến mất, giữ ẩn với dịch vụ cũ. Bấm AI mở tab qua main.qml và overlay-ui.sh. Không thay đổi bản không cài AI. Thử riêng thứ tự hiển thị, vùng bấm, lock và mất dịch vụ. Chạy lại test liên quan và kiểm tra gói cài.
- [ ] Nghiệm thu. Chạy toàn bộ QML 9 cấu hình, Go trên index, IME, fcitx5 và Unikey trên KWin riêng, máy ảo Plasma với agy giả. Đối chiếu với b6269c8 và thử bỏ từng thay đổi trên bản sao. Ghi lại phạm vi và kết quả thực tế. Cài máy, khởi động lại Plasma, gửi qua Island, push hoặc merge cần chủ máy cho phép riêng.

## Chạy kiểm tra riêng

- Trong `island-ai`, chạy `go test -race -count=1 -run '^TestCompactBusy' ./internal/broker` với bộ nhớ đệm Go đã có đủ gói. Các bài này dùng worker giả và bus riêng. Đặt `ISLAND_QMLTESTRUNNER` thành đường dẫn tuyệt đối tới qmltestrunner của Qt 6 rồi chạy `go test -race -count=1 -v -run '^(TestCompactOpener|TestTheIslandHearsOpen)' ./internal/broker`. Kiểm tra kết quả để chắc chắn không có SKIP.
- Chạy `bash tests/agyvm/kde/cycles/overlay_test.sh`. Để thử vùng bấm, sao chép thư mục `../plasmoids/island/contents/ui` vào một thư mục tạm, đặt bản sao của `../shared` bên trong với tên `shared`. Chạy lần lượt `ui/copy.sh` và `ui/overlay-ui.sh` với đối số là đường dẫn thư mục giao diện tạm. Đặt bản sao `tests/compact/tst_Compact.qml` bên cạnh `IslandCompact.qml`, chạy qmltestrunner Qt 6 với `-input` trỏ vào tệp kiểm tra. Dùng HOME tạm, không nối bus desktop, Qt offscreen và bộ dựng hình software. Chạy lại cho Basic, Fusion và org.kde.desktop ở hệ số 1, 1.5 và 2. Với org.kde.desktop, dùng QT_QPA_PLATFORMTHEME=kde và chọn Breeze trong kdeglobals của HOME tạm để Qt nạp bộ biểu tượng.
- Trên máy ảo với agy giả, kịch bản `desktop queue` lưu thêm ảnh `queue-compact.png` sau khi đóng Island trong lúc tin thứ hai còn chờ. Kiểm tra ảnh và kết quả gửi tự động khi Island vẫn đóng.
