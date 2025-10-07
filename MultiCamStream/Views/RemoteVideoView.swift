import SwiftUI
import AVFoundation
import Combine

class VideoDisplayUIView: UIView {
    
    // Giữ một tham chiếu đến layer hiển thị video
    let displayLayer: AVSampleBufferDisplayLayer
    
    override init(frame: CGRect) {
        self.displayLayer = AVSampleBufferDisplayLayer()
        super.init(frame: frame)
        
        // Thiết lập ban đầu
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // Hàm này được gọi tự động mỗi khi kích thước của UIView này thay đổi.
    // Đây là chìa khóa để sửa lỗi màn hình đen.
    override func layoutSubviews() {
        super.layoutSubviews()
        // Luôn đảm bảo frame của displayLayer bằng với bounds của view cha.
        displayLayer.frame = self.bounds
    }
    
    // Hàm để nhận sample buffer từ bên ngoài và đưa vào layer để hiển thị
    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        displayLayer.enqueue(sampleBuffer)
    }
}


// Cầu nối giữa SwiftUI và VideoDisplayUIView của UIKit
struct RemoteVideoView: UIViewRepresentable {
    
    @ObservedObject var networkManager: NetworkManager

    func makeUIView(context: Context) -> VideoDisplayUIView {
        // Tạo ra view tùy chỉnh của chúng ta
        let view = VideoDisplayUIView()
        
        // Thiết lập coordinator để lắng nghe dữ liệu từ NetworkManager
        context.coordinator.setup(for: view)
        
        return view
    }
    
    func updateUIView(_ uiView: VideoDisplayUIView, context: Context) {
        // Không cần code ở đây vì `layoutSubviews` đã xử lý việc cập nhật kích thước
        // và Coordinator xử lý việc cập nhật video.
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    // Lớp trung gian lắng nghe dữ liệu video và chuyển nó cho VideoDisplayUIView
    class Coordinator {
        var parent: RemoteVideoView
        private var cancellable: AnyCancellable?
        private weak var view: VideoDisplayUIView?

        init(parent: RemoteVideoView) {
            self.parent = parent
        }
        
        func setup(for view: VideoDisplayUIView) {
            self.view = view
            
            // Hủy lắng nghe cũ nếu có để tránh memory leak
            cancellable?.cancel()
            
            // Lắng nghe publisher remoteSampleBuffer từ NetworkManager
            self.cancellable = parent.networkManager.$remoteSampleBuffer
                .receive(on: DispatchQueue.main)
                .sink { [weak self] sampleBuffer in
                    
                    // >>> THAY THẾ TOÀN BỘ NỘI DUNG CỦA SINK BẰNG ĐOẠN NÀY <<<
                    if let validBuffer = sampleBuffer {
                        print("✅ UI: Nhận được 1 sample buffer HỢP LỆ. Đang gửi tới layer...")
                        self?.view?.enqueue(validBuffer)
                        
                        // Kiểm tra trạng thái layer ngay sau khi gửi frame
                        if let layer = self?.view?.displayLayer, layer.status == .failed {
                            print("❌ LỖI LAYER: Layer báo lỗi: \(layer.error?.localizedDescription ?? "Không rõ")")
                        }
                        
                    } else {
                        print("⚠️ UI WARNING: Nhận được 1 sample buffer bị NIL!")
                    }
                }
        }
    }
}
