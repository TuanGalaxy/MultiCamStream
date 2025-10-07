import Foundation
import AVFoundation
import Combine
import VideoToolbox

protocol CameraManagerDelegate {
    func cameraManager(didOutput encodedData: Data)
    func cameraManager(didOutputSPS sps: Data, pps: Data)
}

class CameraManager: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    
    @Published var captureSession: AVCaptureSession?
    private var compressionSession: VTCompressionSession?
    var delegate: CameraManagerDelegate?
    private let sessionQueue = DispatchQueue(label: "sessionQueue")
    
    // Thêm một biến trạng thái để đảm bảo chúng ta chỉ gửi SPS/PPS một lần duy nhất.
    private var didSendFormatDescription = false
    
    override init() {
        super.init()
    }
    
    deinit {
        if let session = compressionSession {
            VTCompressionSessionInvalidate(session)
            print("✅ VTCompressionSession đã được hủy.")
        }
    }
    
    func setupAndStartCaptureSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Reset trạng thái khi bắt đầu một session mới
            self.didSendFormatDescription = false

            let session = AVCaptureSession()
            session.sessionPreset = .hd1280x720

            guard let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let videoDeviceInput = try? AVCaptureDeviceInput(device: videoDevice),
                  session.canAddInput(videoDeviceInput) else {
                print("❌ LỖI: Không thể tạo hoặc thêm input camera.")
                return
            }
            session.addInput(videoDeviceInput)

            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "videoOutputQueue"))
            
            guard session.canAddOutput(videoOutput) else {
                print("❌ LỖI: Không thể thêm output video.")
                return
            }
            session.addOutput(videoOutput)
            
            session.startRunning()
            
            DispatchQueue.main.async {
                self.captureSession = session
                print("✅ CAPTURE SESSION ĐÃ ĐƯỢC GÁN VÀ ĐANG CHẠY.")
            }
        }
    }
    
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        if compressionSession == nil {
            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            setupEncoder(width: Int32(width), height: Int32(height))
        }
        
        guard let session = compressionSession else { return }
        
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        
        VTCompressionSessionEncodeFrame(session, imageBuffer: imageBuffer, presentationTimeStamp: pts, duration: duration, frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil)
    }
    
    private func setupEncoder(width: Int32, height: Int32) {
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: width, height: height, codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: { (outputCallbackRefCon, sourceFrameRefCon, status, infoFlags, sampleBuffer) in
                guard status == noErr, let sampleBuffer = sampleBuffer, let refcon = outputCallbackRefCon else { return }
                let manager = Unmanaged<CameraManager>.fromOpaque(refcon).takeUnretainedValue()
                manager.didEncodeFrame(sampleBuffer: sampleBuffer)
            },
            refcon: Unmanaged.passRetained(self).toOpaque(),
            compressionSessionOut: &compressionSession)
        
        if status == noErr {
            guard let session = compressionSession else { return }
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            print("✅ VTCompressionSession (Bộ mã hóa) đã được tạo thành công.")
        } else {
            print("❌ LỖI: Không thể tạo VTCompressionSession. Status: \(status)")
        }
    }
    
    private func didEncodeFrame(sampleBuffer: CMSampleBuffer) {
        // --- LOGIC MỚI NẰM Ở ĐÂY ---
        
        // 1. Kiểm tra xem đã gửi SPS/PPS chưa.
        if !didSendFormatDescription {
            // Lấy "sách hướng dẫn" (Format Description) từ chính sample buffer.
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else {
                print("❌ LỖI: Không thể lấy Format Description từ sample buffer.")
                return
            }
            
            // Trích xuất SPS và PPS từ format description đó.
            var spsSize: Int = 0, spsCount: Int = 0
            var ppsSize: Int = 0, ppsCount: Int = 0
            var sps: UnsafePointer<UInt8>?
            var pps: UnsafePointer<UInt8>?

            let spsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &sps, parameterSetSizeOut: &spsSize, parameterSetCountOut: &spsCount, nalUnitHeaderLengthOut: nil)
            let ppsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &pps, parameterSetSizeOut: &ppsSize, parameterSetCountOut: &ppsCount, nalUnitHeaderLengthOut: nil)
            
            if spsStatus == noErr, ppsStatus == noErr, let sps = sps, let pps = pps {
                let spsData = Data(bytes: sps, count: spsSize)
                let ppsData = Data(bytes: pps, count: ppsSize)
                
                DispatchQueue.main.async {
                    self.delegate?.cameraManager(didOutputSPS: spsData, pps: ppsData)
                }
                
                // Đánh dấu là đã gửi xong.
                didSendFormatDescription = true
            }
        }
        
        // 2. Lấy dữ liệu video và gửi đi (logic này vẫn như cũ).
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var buffer: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &length, totalLengthOut: nil, dataPointerOut: &buffer)
        guard let buffer = buffer else { return }
        let data = Data(bytes: buffer, count: length)
        
        DispatchQueue.main.async {
            self.delegate?.cameraManager(didOutput: data)
        }
    }
}
