"""Invented conversations, answers and files of the demo. Nothing here is real."""

PLAN = """## Kế hoạch bảy ngày
- **Thứ Hai, thứ Ba:** đọc chương 1 và 2.
- **Thứ Tư, thứ Năm:** làm bài tập chương 3.
- **Thứ Sáu:** làm một đề thử, canh giờ.
- **Cuối tuần:** xem lại lỗi sai, ngủ sớm.

Mỗi buổi học 45 phút, rồi nghỉ 10 phút."""

MESSAGE = """Chào cả nhóm, đây là tóm tắt buổi họp:

- Chốt giao diện mới trước thứ Sáu.
- Viết xong hướng dẫn ngắn trong tuần.
- Thử bản dựng trên máy ảo vào thứ Hai.

Cảm ơn mọi người!"""

MEETING = """## Ba việc chính
- Chốt giao diện mới trước thứ Sáu.
- Viết xong hướng dẫn ngắn trong tuần.
- Thử bản dựng trên máy ảo vào thứ Hai."""

STORE = """## Hai cách lưu
- **Tệp riêng:** dễ xoá, dễ sao lưu.
- **SQLite:** tìm nhanh, ít hỏng khi mất điện.

```go
db, err := sql.Open("sqlite", path)
if err != nil {
    return err
}
```"""

# The answer the composer clip stops half way.
TRIP = """## Đà Lạt ba ngày
- **Ngày 1:** hồ Xuân Hương, chợ đêm và một ly sữa đậu nành nóng.
- **Ngày 2:** đồi chè Cầu Đất vào sáng sớm, chiều ghé thác Datanla.
- **Ngày 3:** vườn hoa thành phố, mua mứt dâu làm quà rồi ra bến xe.

Nên mang áo ấm, vì buổi tối trời se lạnh. Đặt phòng gần chợ để đi bộ được.

Nếu trời mưa, hãy đổi sang ga Đà Lạt và một quán cà phê yên tĩnh."""


def answer_for(question):
    q = question.lower()
    if "tin nhắn" in q:
        return MESSAGE
    if "ôn thi" in q:
        return PLAN
    if "đà lạt" in q:
        return TRIP
    return "Mình đã đọc. Bạn muốn mình làm gì tiếp theo?"


# name -> (kind, bytes); what the folder chosen for "@" holds
FOLDER_FILES = {
    "de-cuong-on-thi.pdf": ("pdf", 482113),
    "de-thi-thu.pdf": ("pdf", 214870),
    "ghi-chu-hop.txt": ("text", 1290),
    "lich-da-lat.txt": ("text", 2048),
    "ve-xe.pdf": ("pdf", 96500),
}

# (title, model, minutes ago, pinned); the second is the one the main clip goes on with
ROWS = [
    ("Kế hoạch bản tin tháng Một", "Hydrogen", 3200, True),
    ("Họp nhóm thiết kế", "Hydrogen", 22, False),
    ("Sửa lỗi biên dịch trên Fedora 43", "Neon", 338, False),
    ("Dịch thư mời họp sang tiếng Anh", "Carbon", 1450, False),
    ("Thực đơn cho cả tuần", "Hydrogen", 1720, False),
    ("Lịch tập chạy 10 km", "Neon", 4400, False),
    ("So sánh ba gói lưu trữ đám mây", "Carbon", 6100, False),
    ("Công thức phở gà", "Hydrogen", 14500, False),
    ("Đặt vé tàu về quê dịp Tết", "Neon", 21600, False),
    ("Giải thích hợp đồng thuê nhà", "Hydrogen", 40400, False),
    ("Gợi ý quà sinh nhật cho mẹ", "Carbon", 44600, False),
]

# title -> (question, names of its files, answer)
TALKS = {
    "Họp nhóm thiết kế": ("Tóm tắt ghi chú họp giúp mình", ["ghi-chu-hop.txt"], MEETING),
}
STORE_TALK = ("Hai cách lưu lịch sử trò chuyện", "So sánh hai cách lưu lịch sử giúp mình", [], STORE)

# A talk that fits the tab at its natural size, for the still pictures.
SHORT_TALK = ("Món tối nhanh cho hai người", "Gợi ý món tối nhanh cho hai người", [],
              """Ba món làm trong 20 phút:

- **Trứng đảo cà chua**, ăn với cơm nóng.
- **Canh rau ngót** nấu thịt băm.
- **Đậu phụ sốt cà**, rắc thêm hành.""")

# A second turn after STORE_TALK, so that the large tab has something to fill it.
FOLLOW_UP = ("Với SQLite thì sao lưu thế nào?", """Chép tệp khi chương trình đang ghi dễ bị hỏng. Hai cách an toàn:

1. Dùng lệnh `.backup` của `sqlite3`.
2. Chạy `VACUUM INTO 'ban-sao.db'`.""")
