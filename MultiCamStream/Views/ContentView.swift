import SwiftUI
import CoreMedia

struct ContentView: View {
    
    @StateObject private var networkManager = NetworkManager()
    @StateObject private var cameraManager = CameraManager()
    
    @State private var isHost = false
    @State private var showLocalCamera = false
    
    var body: some View {
        NavigationView {
            VStack(spacing: 15) {
                
                ZStack {
                    // BƯỚC 1: Luôn đặt một nền đen ở lớp dưới cùng.
                    // Nền này sẽ giãn ra để lấp đầy không gian của ZStack,
                    // tạo ra một "khung" cho RemoteVideoView.
                    Color.red

                    // BƯỚC 2: Hiển thị video nếu là host và đã có buffer
                    if isHost {
                        // Chỉ hiển thị video view khi đã có dữ liệu
                        if networkManager.remoteSampleBuffer != nil {
                            RemoteVideoView(networkManager: networkManager)
                        } else {
                            // Nếu chưa có dữ liệu thì hiển thị text chờ
                            Text("Đang chờ tín hiệu từ máy khách...")
                                .foregroundColor(.white)
                        }
                    }
                    
                    // Hiển thị camera của chính mình nếu là client
                    if !isHost && showLocalCamera {
                        CameraPreviewView(cameraManager: cameraManager)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray, lineWidth: 1))
                .aspectRatio(9/16, contentMode: .fit)
                .frame(height: 300)
                
                // Hàng nút điều khiển
                HStack {
                    if !isHost {
                        Button("Bật Camera") {
                            showLocalCamera = true
                            cameraManager.delegate = self
                            cameraManager.setupAndStartCaptureSession()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    
                    Button("Tạo phòng") {
                        isHost = true
                        showLocalCamera = false
                        networkManager.startBroadcasting()
                        networkManager.startListening()
                    }
                    .buttonStyle(.bordered)
                    .tint(.blue)
                    
                    Button("Tìm phòng") {
                        isHost = false
                        networkManager.startBrowsing()
                    }
                    .buttonStyle(.bordered)
                    .tint(.green)
                }
                
                Divider()
                
                Text(isHost ? "Phòng của bạn đang được quảng bá..." : "Chọn phòng để tham gia:")
                
                List(networkManager.foundServices, id: \.self) { service in
                    Button(service.name) {
                        if !isHost {
                            networkManager.connect(to: service)
                        }
                    }
                }
                .listStyle(.plain)
                .navigationTitle("MultiCam Stream")
            }
            .padding()
        }
    }
}

extension ContentView: CameraManagerDelegate {
    
    func cameraManager(didOutputSPS sps: Data, pps: Data) {
        if !isHost {
            networkManager.send(sps: sps)
            networkManager.send(pps: pps)
        }
    }
    
    func cameraManager(didOutput encodedData: Data) {
        if !isHost {
            networkManager.send(videoData: encodedData)
        }
    }
}

#Preview {
    ContentView()
}
