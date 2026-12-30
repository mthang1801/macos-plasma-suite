# Island AI thuần chat · Kế hoạch TDD

Theo [thiết kế đã chốt](../specs/2026-12-29-island-ai-chat-only-design.md). Nhánh island/chat-only tách từ e23c9bf, giữ thay đổi thu gọn cad0295. Nhánh thử nghiệm và dữ liệu máy chính giữ nguyên.

1. Neon kiểm tra ↑/↓ bằng sự kiện thật trong bộ QML. Kiểm tra dòng đầu, cuối, giữa, xuống dòng tự động, bộ gõ và menu @. Sau khi xác nhận hành vi cũ trượt, Helium sửa xử lý phím trong TrialChat.qml. Astra so sánh và chạy lại.
2. Neon chuyển các kỳ vọng giao diện cũ sang giao diện chat, giữ kiểm tra dừng, focus và chống mất nội dung. Helium thu gọn giao diện ở TrialChat.qml, AgentPanel.qml và danh sách phát hành khi cần. Kiểm tra cả chiều rộng nhỏ nhất. Không thay dịch vụ hoặc giao thức.
3. Neon review và xử lý lỗi đã xác nhận theo TDD. Astra kiểm tra diff, Go, QML, bộ gõ thật và VM ngoại tuyến với agy giả. Giữ lịch sử, tệp, sửa, gửi lại, hủy, hàng đợi, kết xuất, resize và AI thu gọn. Chưa cài, chưa commit, chưa push.
