import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    
    // Giữ một tham chiếu đến CameraManager
    @ObservedObject var cameraManager: CameraManager

    // Hàm này tạo ra UIView thực tế để hiển thị.
    func makeUIView(context: Context) -> VideoPreviewUIView {
        let view = VideoPreviewUIView()
        view.backgroundColor = .blue
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        
        // Gán session TỪ CameraManager VÀO view.
        // Đây là bước kết nối quan trọng nhất.
        view.session = cameraManager.captureSession
        
        return view
    }
    
    // Hàm này được gọi khi SwiftUI có cập nhật.
    // Trong trường hợp này, chúng ta đảm bảo session luôn được cập nhật.
    func updateUIView(_ uiView: VideoPreviewUIView, context: Context) {
        uiView.session = cameraManager.captureSession
    }
}
