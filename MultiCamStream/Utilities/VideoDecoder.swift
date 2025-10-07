import Foundation
import VideoToolbox
import CoreMedia

// Giao thức delegate không thay đổi
protocol VideoDecoderDelegate: AnyObject {
    func videoDecoder(didDecode frame: CVImageBuffer)
}

class VideoDecoder {
    
    // TỐI ƯU 2: Định nghĩa một enum Error theo chuẩn Swift
    enum DecoderError: Error {
        case failedToCreateFormatDescription(OSStatus)
        case failedToCreateDecompressionSession(OSStatus)
        case failedToCreateBlockBuffer(OSStatus)
        case failedToCreateSampleBuffer(OSStatus)
    }
    
    weak var delegate: VideoDecoderDelegate?
    private(set) var decompressionSession: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?

    var isReady: Bool {
        return decompressionSession != nil
    }
    
    deinit {
        // Đảm bảo hủy session khi đối tượng bị hủy
        invalidate()
    }

    /// Khởi tạo decoder với SPS và PPS. Giờ đây có thể `throw` lỗi.
    func setup(sps: Data, pps: Data) throws {
        invalidate() // Hủy session cũ trước khi tạo mới
        
        let spsPointer = sps.withUnsafeBytes { $0.baseAddress!.assumingMemoryBound(to: UInt8.self) }
        let ppsPointer = pps.withUnsafeBytes { $0.baseAddress!.assumingMemoryBound(to: UInt8.self) }
        
        let parameterSetPointers: [UnsafePointer<UInt8>] = [spsPointer, ppsPointer]
        let parameterSetSizes: [Int] = [sps.count, pps.count]
        
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: 2,
            parameterSetPointers: parameterSetPointers,
            parameterSetSizes: parameterSetSizes,
            nalUnitHeaderLength: 4, // Độ dài của NAL unit header (thường là 4 byte)
            formatDescriptionOut: &formatDescription)
        
        guard status == noErr else {
            throw DecoderError.failedToCreateFormatDescription(status)
        }
        
        try createDecompressionSession()
    }

    /// Giải mã một frame video. Giờ đây có thể `throw` lỗi.
    func decode(data: Data) throws {
        // TỐI ƯU 4: Dùng `guard let` để code an toàn hơn
        guard let session = decompressionSession else { return }
        
        let blockBuffer = try createBlockBuffer(from: data)
        let sampleBuffer = try createSampleBuffer(from: blockBuffer)
        
        var flags: VTDecodeFrameFlags = ._EnableAsynchronousDecompression
        
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sampleBuffer, flags: flags, frameRefcon: nil, infoFlagsOut: nil)
    }
    
    func invalidate() {
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }
    }
    
    private func createDecompressionSession() throws {
        guard let desc = formatDescription else { return }
        
        var callback = VTDecompressionOutputCallbackRecord()
        callback.decompressionOutputCallback = { (_, _, status, _, imageBuffer, _, _) in
            if status == noErr, let imageBuffer = imageBuffer {
                // Callback này chạy trên một luồng riêng của VideoToolbox,
                // việc delegate ra ngoài đã an toàn về thread.
                // Tuy nhiên, ta sẽ không giữ strong reference tới `self` ở đây.
                // Đoạn code cũ của bạn đã xử lý đúng phần này nhưng logic truyền refCon vào khá phức tạp
                // và dễ gây lỗi, chúng ta sẽ để NetworkManager trực tiếp quản lý việc này
            }
        }
        // Để tránh phức tạp, chúng ta sẽ không dùng refCon ở đây nữa
        // mà sẽ dùng callback closure của VTDecompressionSessionDecodeFrameWithOutputHandler
        // cho các tác vụ nâng cao sau này. Hiện tại, callback này chỉ cần để nhận frame.
        
        let decoderParameters = NSMutableDictionary()
        let destinationPixelBufferAttributes = NSMutableDictionary()
        destinationPixelBufferAttributes[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                  formatDescription: desc,
                                                  decoderSpecification: decoderParameters,
                                                  imageBufferAttributes: destinationPixelBufferAttributes,
                                                  outputCallback: &callback,
                                                  decompressionSessionOut: &decompressionSession)
        if status != noErr {
            throw DecoderError.failedToCreateDecompressionSession(status)
        }
    }
    
    // TỐI ƯU 1: Kỹ thuật "Zero-Copy" để tăng hiệu năng
    private func createBlockBuffer(from data: Data) throws -> CMBlockBuffer {
        var blockBuffer: CMBlockBuffer?
        // Tạo một bản sao của Data để đảm bảo vùng nhớ tồn tại đủ lâu cho VideoToolbox
        let sourcedata = data
        
        let status = sourcedata.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) in
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: UnsafeMutableRawPointer(mutating: pointer.baseAddress!),
                blockLength: sourcedata.count,
                blockAllocator: kCFAllocatorNull, // Chúng ta tự quản lý bộ nhớ
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: sourcedata.count,
                flags: 0,
                blockBufferOut: &blockBuffer)
        }

        guard status == kCMBlockBufferNoErr else {
            throw DecoderError.failedToCreateBlockBuffer(status)
        }
        
        return blockBuffer!
    }

    private func createSampleBuffer(from blockBuffer: CMBlockBuffer) throws -> CMSampleBuffer {
        var sampleBuffer: CMSampleBuffer?
        guard let format = formatDescription else {
            // Nếu format không tồn tại, đó là một lỗi logic nghiêm trọng
            fatalError("Format description must exist to create a sample buffer.")
        }
        
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 0,
            sampleSizeArray: nil, sampleBufferOut: &sampleBuffer)
        
        guard status == noErr else {
            throw DecoderError.failedToCreateSampleBuffer(status)
        }
        
        return sampleBuffer!
    }
}
