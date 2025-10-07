import UIKit
import AVFoundation

class VideoPreviewUIView: UIView {

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        guard let layer = layer as? AVCaptureVideoPreviewLayer else {
            fatalError("Lỗi: Layer của view không phải là AVCaptureVideoPreviewLayer.")
        }
        return layer
    }
    
    var session: AVCaptureSession? {
        get {
            return videoPreviewLayer.session
        }
        set {
            DispatchQueue.main.async {
                self.videoPreviewLayer.session = newValue
            }
        }
    }
    
    override class var layerClass: AnyClass {
        return AVCaptureVideoPreviewLayer.self
    }
}
