/*
See the LICENSE.txt file for this sample’s licensing information.

Abstract:
The sample app shows how to use Vision person segmentation and detect face
 to perform realtime image masking effects.
*/

import UIKit
import Vision
import MetalKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import PhotosUI

final class ViewController: UIViewController {
    
    // The Vision requests and the handler to perform them.
    private let requestHandler = VNSequenceRequestHandler()
    private var facePoseRequest: VNDetectFaceRectanglesRequest!
    private var segmentationRequest = VNGeneratePersonSegmentationRequest()
    
    // A structure that contains RGB color intensity values.
    private var colors: AngleColors?
    
    // Background State
    enum BackgroundMode: Int {
        case colors = 0
        case green = 1
        case image = 2
        case video = 3
    }
    
    private var currentBackgroundMode: BackgroundMode = .colors
    private var backgroundImage: CIImage?
    private var backgroundVideoPlayer: AVPlayer?
    private var backgroundVideoOutput: AVPlayerItemVideoOutput?
    
    // Recording State
    private var isRecording = false
    private var assetWriter: AVAssetWriter?
    private var assetWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingStartTime: CMTime?
    
    // UI Elements
    private let cameraButton = UIButton(type: .system)
    private let precisionControl = UISegmentedControl(items: ["Balanced", "Fast", "Accurate"])
    private let modeControl = UISegmentedControl(items: ["Colors", "Green", "Image", "Video"])
    private let pickMediaButton = UIButton(type: .system)
    private let recordButton = UIButton(type: .system)
    
    // Camera State
    public var currentCameraPosition: AVCaptureDevice.Position = .front
    
    @IBOutlet weak var cameraView: MTKView! {
        didSet {
            guard metalDevice == nil else { return }
            setupMetal()
            setupCoreImage()
            setupCaptureSession()
        }
    }
    
    // The Metal pipeline.
    public var metalDevice: MTLDevice!
    public var metalCommandQueue: MTLCommandQueue!
    
    // The Core Image pipeline.
    public var ciContext: CIContext!
    public var currentCIImage: CIImage? {
        didSet {
            cameraView.draw()
        }
    }
    
    // The capture session that provides video frames.
    public var session: AVCaptureSession?
    
    // Serial queue for session configuration
    public let sessionQueue = DispatchQueue(label: "sessionQueue")
    
    // Serial queue for video processing
    public let videoProcessingQueue = DispatchQueue(label: "videoProcessingQueue")
    
    // MARK: - ViewController LifeCycle Methods
    
    override func viewDidLoad() {
        super.viewDidLoad()
        intializeRequests()
        setupUI()
    }
    
    deinit {
        session?.stopRunning()
    }
    
    // MARK: - Prepare Requests
    
    private func intializeRequests() {
        
        // Create a request to detect face rectangles.
        facePoseRequest = VNDetectFaceRectanglesRequest { [weak self] request, _ in
            guard let face = request.results?.first as? VNFaceObservation else { return }
            // Generate RGB color intensity values for the face rectangle angles.
            self?.colors = AngleColors(roll: face.roll, pitch: face.pitch, yaw: face.yaw)
        }
        facePoseRequest.revision = VNDetectFaceRectanglesRequestRevision3
        
        // Create a request to segment a person from an image.
        segmentationRequest = VNGeneratePersonSegmentationRequest()
        segmentationRequest.qualityLevel = .balanced
        segmentationRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }
    
    // MARK: - Perform Requests
    
    private func processVideoFrame(_ framePixelBuffer: CVPixelBuffer) {
        // Perform the requests on the pixel buffer that contains the video frame.
        try? requestHandler.perform([facePoseRequest, segmentationRequest],
                                    on: framePixelBuffer,
                                    orientation: .right)
        
        // Get the pixel buffer that contains the mask image.
        guard let maskPixelBuffer =
                segmentationRequest.results?.first?.pixelBuffer else { return }
        
        // Process the images.
        blend(original: framePixelBuffer, mask: maskPixelBuffer)
        
        // Handle Recording
        if isRecording, let currentImage = currentCIImage {
             recordFrame(image: currentImage)
        }
    }
    
    // MARK: - Process Results
    
    // Performs the blend operation.
    // Performs the blend operation.
    private func blend(original framePixelBuffer: CVPixelBuffer,
                       mask maskPixelBuffer: CVPixelBuffer) {
        
        // Create CIImage objects for the video frame and the segmentation mask.
        let originalImage = CIImage(cvPixelBuffer: framePixelBuffer).oriented(.right)
        var maskImage = CIImage(cvPixelBuffer: maskPixelBuffer)
        
        // Scale the mask image to fit the bounds of the video frame.
        let scaleX = originalImage.extent.width / maskImage.extent.width
        let scaleY = originalImage.extent.height / maskImage.extent.height
        maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        
        var backgroundImage: CIImage?
        
        switch currentBackgroundMode {
        case .colors:
            // Remove the optionality from generated color intensities or exit early.
            if let colors = colors {
                // Define RGB vectors for CIColorMatrix filter.
                let vectors = [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: colors.red),
                    "inputGVector": CIVector(x: 0, y: 0, z: 0, w: colors.green),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: colors.blue)
                ]
                // Create a colored background image.
                backgroundImage = maskImage.applyingFilter("CIColorMatrix", parameters: vectors)
            } else {
                 backgroundImage = CIImage(color: .black).cropped(to: originalImage.extent)
            }
            
        case .green:
            backgroundImage = CIImage(color: .green).cropped(to: originalImage.extent)
            
        case .image:
            if let bg = self.backgroundImage {
                 // Scale bg to fit
                 let scaleX = originalImage.extent.width / bg.extent.width
                 let scaleY = originalImage.extent.height / bg.extent.height
                 backgroundImage = bg.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            } else {
                 backgroundImage = CIImage(color: .gray).cropped(to: originalImage.extent)
            }
            
        case .video:
            if let output = backgroundVideoOutput {
                let hostTime = CACurrentMediaTime()
                let itemTime = output.itemTime(forHostTime: hostTime)
                
                if output.hasNewPixelBuffer(forItemTime: itemTime),
                   let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    let videoImage = CIImage(cvPixelBuffer: pixelBuffer)
                    let scaleX = originalImage.extent.width / videoImage.extent.width
                    let scaleY = originalImage.extent.height / videoImage.extent.height
                    backgroundImage = videoImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                } else {
                     backgroundImage = CIImage(color: .black).cropped(to: originalImage.extent)
                }
            } else {
                 backgroundImage = CIImage(color: .black).cropped(to: originalImage.extent)
            }
        }
        
        // Blend the original, background, and mask images.
        let blendFilter = CIFilter.blendWithRedMask()
        blendFilter.inputImage = originalImage
        blendFilter.backgroundImage = backgroundImage
        blendFilter.maskImage = maskImage
        
        // Set the new, blended image as current.
        currentCIImage = blendFilter.outputImage?.oriented(.left)
    }
    
    // MARK: - UI Setup & Actions
    
    // MARK: - UI Setup & Actions
    
    private func setupUI() {
        // Setup Camera Button
        let config = UIImage.SymbolConfiguration(pointSize: 30, weight: .bold, scale: .medium)
        let image = UIImage(systemName: "arrow.triangle.2.circlepath.camera", withConfiguration: config)
        cameraButton.setImage(image, for: .normal)
        cameraButton.tintColor = .white
        cameraButton.addTarget(self, action: #selector(switchCameraTapped), for: .touchUpInside)
        
        // Setup Precision Control (Top)
        precisionControl.selectedSegmentIndex = 0 // Balanced
        precisionControl.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        precisionControl.selectedSegmentTintColor = .white
        precisionControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        precisionControl.setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        precisionControl.addTarget(self, action: #selector(precisionChanged(_:)), for: .valueChanged)
        
        // Setup Mode Control (Bottom)
        modeControl.selectedSegmentIndex = 0
        modeControl.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        modeControl.selectedSegmentTintColor = .white
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        modeControl.addTarget(self, action: #selector(modeChanged(_:)), for: .valueChanged)
        
        // Setup Pick Media Button
        pickMediaButton.setImage(UIImage(systemName: "photo.on.rectangle"), for: .normal)
        pickMediaButton.tintColor = .white
        pickMediaButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        pickMediaButton.layer.cornerRadius = 8
        pickMediaButton.isHidden = true
        pickMediaButton.addTarget(self, action: #selector(pickMediaTapped), for: .touchUpInside)
        
        // Setup Record Button
        let recordIcon = UIImage(systemName: "circle.fill")
        recordButton.setImage(recordIcon, for: .normal)
        recordButton.tintColor = .red
        recordButton.backgroundColor = UIColor.white.withAlphaComponent(0.8)
        recordButton.layer.cornerRadius = 30
        recordButton.addTarget(self, action: #selector(recordButtonTapped), for: .touchUpInside)
        
        // Layout
        cameraButton.translatesAutoresizingMaskIntoConstraints = false
        precisionControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        pickMediaButton.translatesAutoresizingMaskIntoConstraints = false
        recordButton.translatesAutoresizingMaskIntoConstraints = false
        
        view.addSubview(cameraButton)
        view.addSubview(precisionControl)
        view.addSubview(modeControl)
        view.addSubview(pickMediaButton)
        view.addSubview(recordButton)
        
        NSLayoutConstraint.activate([
            // Top Controls
            cameraButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            cameraButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            
            precisionControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            precisionControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            
            // Bottom Controls
            recordButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            recordButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            recordButton.widthAnchor.constraint(equalToConstant: 60),
            recordButton.heightAnchor.constraint(equalToConstant: 60),
            
            modeControl.bottomAnchor.constraint(equalTo: recordButton.topAnchor, constant: -20),
            modeControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            modeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            modeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            
            pickMediaButton.centerYAnchor.constraint(equalTo: modeControl.centerYAnchor),
            pickMediaButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            pickMediaButton.widthAnchor.constraint(equalToConstant: 44),
            pickMediaButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }
    
    // MARK: - Actions
    
    @objc private func switchCameraTapped() {
        currentCameraPosition = (currentCameraPosition == .front) ? .back : .front
        switchCameraInput()
    }
    
    @objc private func precisionChanged(_ sender: UISegmentedControl) {
        let index = sender.selectedSegmentIndex
        videoProcessingQueue.async { [weak self] in
            switch index {
            case 0:
                self?.segmentationRequest.qualityLevel = .balanced
            case 1:
                self?.segmentationRequest.qualityLevel = .fast
            case 2:
                self?.segmentationRequest.qualityLevel = .accurate
            default:
                break
            }
        }
    }
    
    @objc private func modeChanged(_ sender: UISegmentedControl) {
        guard let mode = BackgroundMode(rawValue: sender.selectedSegmentIndex) else { return }
        currentBackgroundMode = mode
        pickMediaButton.isHidden = (mode != .image && mode != .video)
        
        if mode == .video {
            backgroundVideoPlayer?.play()
        } else {
            backgroundVideoPlayer?.pause()
        }
    }
    
    @objc private func pickMediaTapped() {
        let picker = UIImagePickerController()
        picker.delegate = self
        picker.sourceType = .photoLibrary
        picker.mediaTypes = ["public.image", "public.movie"]
        present(picker, animated: true)
    }
    
    @objc private func recordButtonTapped() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }
    
    // MARK: - Recording Methods
    
    private func startRecording() {
        let fileName = UUID().uuidString + ".mov"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        
        do {
            assetWriter = try AVAssetWriter(outputURL: fileURL, fileType: .mov)
            
            let outputSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: cameraView.drawableSize.width,
                AVVideoHeightKey: cameraView.drawableSize.height
            ]
            
            assetWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
            assetWriterInput?.expectsMediaDataInRealTime = true
            
            let sourcePixelBufferAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: cameraView.drawableSize.width,
                kCVPixelBufferHeightKey as String: cameraView.drawableSize.height
            ]
            
            pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: assetWriterInput!, sourcePixelBufferAttributes: sourcePixelBufferAttributes)
            
            if assetWriter!.canAdd(assetWriterInput!) {
                assetWriter!.add(assetWriterInput!)
                assetWriter!.startWriting()
                assetWriter!.startSession(atSourceTime: .zero) // Will be updated with first frame
                isRecording = true
                recordingStartTime = nil
                
                DispatchQueue.main.async {
                    self.recordButton.setImage(UIImage(systemName: "stop.fill"), for: .normal)
                }
            }
        } catch {
            print("Failed to start recording: \(error)")
        }
    }
    
    private func stopRecording() {
        isRecording = false
        assetWriterInput?.markAsFinished()
        assetWriter?.finishWriting { [weak self] in
            guard let self = self, let outputURL = self.assetWriter?.outputURL else { return }
            self.assetWriter = nil
            self.assetWriterInput = nil
            self.pixelBufferAdaptor = nil
            
            DispatchQueue.main.async {
                self.recordButton.setImage(UIImage(systemName: "circle.fill"), for: .normal)
                self.saveVideoToLibrary(url: outputURL)
            }
        }
    }
    
    private func recordFrame(image: CIImage) {
        guard let writer = assetWriter,
              let input = assetWriterInput,
              let adaptor = pixelBufferAdaptor,
              writer.status == .writing else { return }
        
        let presentationTime: CMTime
        if let startTime = recordingStartTime {
             presentationTime = CMClockGetTime(CMClockGetHostTimeClock()) - startTime
        } else {
             presentationTime = .zero
             recordingStartTime = CMClockGetTime(CMClockGetHostTimeClock())
        }
        
        // Wait until input is ready
        if input.isReadyForMoreMediaData {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
            
            if let pixelBuffer = pixelBuffer {
                // Render CIImage to CVPixelBuffer
                // Scale needed?
                let targetSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
                let scaleX = targetSize.width / image.extent.width
                let scaleY = targetSize.height / image.extent.height
                let scaledImage = image.transformed(by: .init(scaleX: scaleX, y: scaleY))
                
                ciContext.render(scaledImage, to: pixelBuffer)
                
                adaptor.append(pixelBuffer, withPresentationTime: presentationTime)
            }
        }
    }
    
    private func saveVideoToLibrary(url: URL) {
        PHPhotoLibrary.requestAuthorization { status in
            if status == .authorized {
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }) { success, error in
                    if success {
                        print("Video saved successfully")
                    } else {
                        print("Error saving video: \(String(describing: error))")
                    }
                }
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension ViewController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Grab the pixelbuffer frame from the camera output
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        processVideoFrame(pixelBuffer)
    }
}

// MARK: - UIImagePickerControllerDelegate

extension ViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
        picker.dismiss(animated: true)
        
        if let image = info[.originalImage] as? UIImage {
            let ciImage = CIImage(image: image)
            self.backgroundImage = ciImage?.oriented(.downMirrored) // Fix orientation if needed
            self.currentBackgroundMode = .image
            
        } else if let videoURL = info[.mediaURL] as? URL {
            let playerItem = AVPlayerItem(url: videoURL)
            let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: settings)
            playerItem.add(output)
            
            self.backgroundVideoPlayer = AVPlayer(playerItem: playerItem)
            self.backgroundVideoPlayer?.actionAtItemEnd = .none
            self.backgroundVideoOutput = output
            
            // Loop video
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
                self?.backgroundVideoPlayer?.seek(to: .zero)
                self?.backgroundVideoPlayer?.play()
            }
            
            self.backgroundVideoPlayer?.play()
            self.currentBackgroundMode = .video
        }
        
        DispatchQueue.main.async {
            self.modeControl.selectedSegmentIndex = (self.currentBackgroundMode == .image) ? 2 : 3
            self.modeControl.sendActions(for: .valueChanged)
        }
    }
}
