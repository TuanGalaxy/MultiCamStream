import Foundation
import UIKit
import Network
import AVFoundation
import Combine

/// Enum để phân loại các loại gói tin gửi qua mạng.
enum PacketType: UInt8 {
    case sps = 1        // Gói tin chứa dữ liệu SPS
    case pps = 2        // Gói tin chứa dữ liệu PPS
    case videoFrame = 3 // Gói tin chứa một frame video H.264
}

class NetworkManager: NSObject, ObservableObject, NetServiceDelegate, NetServiceBrowserDelegate, VideoDecoderDelegate {
    
    // MARK: - Published Properties
    /// Danh sách các dịch vụ (phòng live) tìm thấy trên mạng.
    @Published var foundServices: [NetService] = []
    /// Frame video đã được giải mã, sẵn sàng để hiển thị trên UI.
    @Published var remoteSampleBuffer: CMSampleBuffer?
    /// Lỗi kết nối để hiển thị trên UI.
    @Published var connectionError: String?

    // MARK: - Private Properties
    private var browser: NetServiceBrowser?
    private var service: NetService?
    private var listener: NWListener?
    private var connection: NWConnection?
    
    private let videoDecoder = VideoDecoder()
    private var spsData: Data?
    private var ppsData: Data?
    private var frameCount: CMTimeValue = 0
    
    /// Buffer để lưu trữ dữ liệu nhận được từ stream TCP.
    private var receivedData = Data()
    /// Hàng đợi riêng để xử lý việc giải mã, tránh ảnh hưởng đến UI.
    private let decoderQueue = DispatchQueue(label: "com.multicam.decoderQueue")
    
    let serviceType = "_multicam._tcp."
    let servicePort: NWEndpoint.Port = 12345
    
    override init() {
        super.init()
        videoDecoder.delegate = self
    }

    // MARK: - Host Logic
    
    /// Bắt đầu quảng bá dịch vụ của máy chủ trên mạng LAN.
    func startBroadcasting() {
        stopBroadcasting()
        service = NetService(domain: "local.", type: serviceType, name: "Phòng live của \(UIDevice.current.name)", port: Int32(servicePort.rawValue))
        service?.delegate = self
        service?.publish()
        print("Host: Bắt đầu quảng bá...")
    }
    
    /// Dừng quảng bá dịch vụ.
    func stopBroadcasting() {
        service?.stop()
        service = nil
        print("Host: Đã dừng quảng bá.")
    }

    /// Bắt đầu lắng nghe các kết nối đến từ máy khách.
    func startListening() {
        do {
            listener = try NWListener(using: .tcp, on: servicePort)
            listener?.stateUpdateHandler = { state in
                if case .ready = state { print("✅ Host: Sẵn sàng nhận kết nối.") }
                if case let .failed(error) = state { print("❌ Host: Lỗi listener: \(error)") }
            }
            listener?.newConnectionHandler = { [weak self] newConnection in
                print("Host: Chấp nhận kết nối mới!")
                // Hủy kết nối cũ nếu có để nhận kết nối mới.
                if let connection = self?.connection {
                    connection.cancel()
                }
                self?.spsData = nil
                self?.ppsData = nil
                self?.receivedData = Data() // Reset buffer
                self?.connection = newConnection
                self?.connection?.start(queue: .global(qos: .userInitiated))
                self?.receive()
            }
            listener?.start(queue: .global(qos: .userInitiated))
        } catch {
            print("❌ Host: Không thể tạo listener: \(error)")
        }
    }

    // MARK: - Client Logic

    /// Bắt đầu tìm kiếm các máy chủ trên mạng.
    func startBrowsing() {
        stopBrowsing()
        print("Client: Bắt đầu tìm kiếm...")
        browser = NetServiceBrowser()
        browser?.delegate = self
        browser?.searchForServices(ofType: serviceType, inDomain: "local.")
    }

    /// Dừng tìm kiếm.
    func stopBrowsing() {
        browser?.stop()
        browser = nil
        DispatchQueue.main.async { self.foundServices.removeAll() }
        print("Client: Đã dừng tìm kiếm.")
    }
    
    /// Kết nối tới một máy chủ đã chọn.
    func connect(to service: NetService) {
        guard self.connection == nil else {
            print("Client: Kết nối đã tồn tại hoặc đang được thiết lập. Bỏ qua.")
            return
        }
        
        print("Client: Đang kết nối tới \(service.name)...")
        let connection = NWConnection(to: .service(name: service.name, type: service.type, domain: service.domain, interface: nil), using: .tcp)
        self.connection = connection
        
        connection.stateUpdateHandler = { [weak self] state in
            // Cập nhật UI phải luôn trên main thread
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch state {
                case .ready:
                    print("✅ Client: Kết nối tới host thành công.")
                    self.connectionError = nil // Xóa lỗi khi thành công
                case .failed(let error):
                    print("❌ Client: Lỗi kết nối: \(error)")
                    self.connectionError = "Kết nối thất bại: \(error.localizedDescription)"
                    connection.cancel()
                    self.connection = nil
                case .cancelled:
                    print("Client: Kết nối đã bị hủy.")
                    self.connection = nil
                default:
                    break
                }
            }
        }
        
        connection.start(queue: .global(qos: .userInitiated))
    }
    
    // MARK: - Data Transmission
    
    func send(sps: Data) {
        let packet = Data([PacketType.sps.rawValue]) + sps
        send(packet: packet)
    }
    
    func send(pps: Data) {
        let packet = Data([PacketType.pps.rawValue]) + pps
        send(packet: packet)
    }
    
    func send(videoData: Data) {
        let packet = Data([PacketType.videoFrame.rawValue]) + videoData
        send(packet: packet)
    }
    
    /// Hàm helper để đóng gói (thêm 4 byte độ dài) và gửi đi bất kỳ gói tin nào.
    private func send(packet: Data) {
        guard !packet.isEmpty else { return }
        var length = UInt32(packet.count).bigEndian
        let lengthData = Data(bytes: &length, count: 4)
        let framedPacket = lengthData + packet
        
        print("➡️ Client: Gửi đi packet \(framedPacket.count) bytes")
        connection?.send(content: framedPacket, completion: .idempotent)
    }
    
    // MARK: - Data Reception (REVISED AND FIXED)

    /// Bắt đầu vòng lặp nhận dữ liệu từ kết nối.
    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] (data, _, isComplete, error) in
            guard let self = self else { return }

            if let data = data, !data.isEmpty {
                print("⬅️ HOST CHECK 1: Nhận được chunk dữ liệu \(data.count) bytes")
                // Thêm dữ liệu mới vào buffer và xử lý
                self.receivedData.append(data)
                self.processDataBuffer()
            }

            if isComplete {
                print("Host: Kết nối đã đóng.")
                self.connection = nil
            } else if let error = error {
                // Lỗi "Operation canceled" có thể xảy ra khi host chủ động hủy kết nối cũ, không cần in ra.
                if error != .posix(.ECANCELED) {
                    print("Host: Lỗi nhận dữ liệu: \(error)")
                }
                self.connection = nil
            } else {
                // Nếu không có lỗi và chưa hoàn tất, tiếp tục vòng lặp nhận
                self.receive()
            }
        }
    }

    /// Xử lý buffer dữ liệu, tách các gói tin dựa trên 4 byte độ dài.
    private func processDataBuffer() {
        // Vòng lặp while để xử lý tất cả các gói tin có trong buffer
        while receivedData.count >= 4 {
            // Đọc 4 byte đầu tiên để lấy độ dài gói tin
            let lengthData = receivedData.prefix(4)
            let packetLength = lengthData.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

            // === SỬA LỖI QUAN TRỌNG NHẤT NẰM Ở ĐÂY ===
            // 1. Kiểm tra xem có phải gói tin rỗng không. Nếu có, loại bỏ nó và bỏ qua.
            guard packetLength > 0 else {
                print("Cảnh báo: Nhận được gói tin có độ dài 0, bỏ qua.")
                receivedData.removeFirst(4) // Bỏ 4 byte độ dài của gói tin rỗng
                continue // Quay lại đầu vòng lặp để xử lý tiếp
            }

            let totalLength = Int(packetLength) + 4

            // 2. Kiểm tra xem đã nhận đủ toàn bộ gói tin chưa
            if receivedData.count >= totalLength {
                // Lấy dữ liệu của gói tin (không bao gồm 4 byte độ dài)
                let packetData = receivedData[4..<totalLength]
                
                // Xử lý gói tin
                handle(packet: Data(packetData))

                // Loại bỏ gói tin đã xử lý khỏi buffer
                receivedData.removeSubrange(0..<totalLength)
            } else {
                // Chưa nhận đủ dữ liệu cho gói tin này, thoát vòng lặp và chờ thêm
                break
            }
        }
    }

    /// Xử lý một gói tin hoàn chỉnh sau khi đã được tách khỏi buffer.
    private func handle(packet: Data) {
        // === THÊM LỚP BẢO VỆ THỨ HAI ===
        // Luôn kiểm tra packet không rỗng trước khi truy cập
        guard !packet.isEmpty, let typeRawValue = packet.first else {
            return
        }
        
        print("🔧 HOST CHECK 2: Đã tách & xử lý packet loại \(typeRawValue)")
        
        guard let type = PacketType(rawValue: typeRawValue) else {
            print("Host: Nhận được packet với type không xác định: \(typeRawValue)")
            return
        }
        
        let payload = packet.dropFirst(1)

        // Sử dụng hàng đợi riêng để xử lý, tránh block main thread
        decoderQueue.async { [weak self] in
            guard let self = self else { return }

            switch type {
            case .sps:
                print("Host: Đã xử lý packet SPS")
                self.spsData = payload
            case .pps:
                print("Host: Đã xử lý packet PPS")
                self.ppsData = payload
            case .videoFrame:
                if self.videoDecoder.isReady {
                    self.videoDecoder.decode(data: payload)
                }
            }
            
            // Sau khi nhận được SPS hoặc PPS, kiểm tra xem đã đủ để setup decoder chưa
            if type == .sps || type == .pps {
                if let sps = self.spsData, let pps = self.ppsData, !self.videoDecoder.isReady {
                    print("Host: Đã có đủ SPS và PPS. Bắt đầu setup decoder...")
                    self.videoDecoder.setup(sps: sps, pps: pps)
                }
            }
        }
    }
    
    // MARK: - VideoDecoderDelegate
    
    func videoDecoder(didDecode frame: CVImageBuffer) {
        print("🎉 HOST CHECK 4: GIẢI MÃ THÀNH CÔNG 1 FRAME!")
        DispatchQueue.main.async {
            // Tạo một dấu thời gian (Presentation Time Stamp - PTS) tăng dần
            // Giả định video đang chạy ở 30-fps (timescale: 30)
            let pts = CMTime(value: self.frameCount, timescale: 30)
            var timingInfo = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            
            var formatDescription: CMFormatDescription?
            let formatDescStatus = CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame, formatDescriptionOut: &formatDescription)
            
            guard formatDescStatus == noErr, let desc = formatDescription else {
                self.remoteSampleBuffer = nil
                return
            }
            
            var sampleBuffer: CMSampleBuffer?
            let sampleBufferStatus = CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: desc, sampleTiming: &timingInfo, sampleBufferOut: &sampleBuffer)
            
            guard sampleBufferStatus == noErr, let buffer = sampleBuffer else {
                self.remoteSampleBuffer = nil
                return
            }
            
            // Gán buffer hợp lệ để UI hiển thị
            self.remoteSampleBuffer = buffer
            
            // Tăng biến đếm để frame tiếp theo có timestamp mới
            self.frameCount += 1
        }
    }
    
    // MARK: - NetServiceBrowserDelegate & NetServiceDelegate
    
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        DispatchQueue.main.async {
            if !self.foundServices.contains(service) { self.foundServices.append(service) }
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        DispatchQueue.main.async {
            if let index = self.foundServices.firstIndex(of: service) { self.foundServices.remove(at: index) }
        }
    }
    
    func netServiceDidPublish(_ sender: NetService) { print("Host: Quảng bá thành công.") }
    func netService(_ sender: NetService, didNotPublish errorDict: [String : NSNumber]) { print("Host: Lỗi quảng bá: \(errorDict)") }
}
