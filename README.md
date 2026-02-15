# Applying Matte Effects to People in Images and Video
Generate image masks for people automatically by using semantic person-segmentation.

## Overview
You can use image masks to make selective adjustments to particular areas of an image. For example, the illustration below shows how to use a mask to perform a blend operation to replace the background behind the subject.
![An illustration of an image-processing operation that blends an original and mask image of a person with a replacement background image. The operation produces a new image that replaces the original background with the background image.][image-1]

In iOS and tvOS 15 and macOS 12, Vision makes it simple for you to generate image masks for people it finds in images and video by using the [VNGeneratePersonSegmentationRequest][1] class. This new request type brings the semantic person-segmentation capabilities found in frameworks like ARKit and AVFoundation to the Vision framework.

The sample app uses the front-facing camera to capture video of the user. It runs a person-segmentation request on each video frame to produce an image mask. Then, it uses Core Image to perform a blend operation that replaces the original video frame’s background with an image that the app dynamically generates and colors based on the user’s head movements. Finally, it renders the image on screen using Metal.

- Note: You must run the sample app on a physical device with iOS 15 or later.


## Prepare the Requests
The app uses two Vision requests to perform its logic: [VNDetectFaceRectanglesRequest][2] and [VNGeneratePersonSegmentationRequest][3]. It uses `VNDetectFaceRectanglesRequest` to detect a bounding rectangle around a person’s face. The observation the request produces also includes the [roll][4], [yaw][5], and new in iOS and tvOS 15 and macOS 12, the [pitch][6] angles of the rectangle. The app uses the angles to dynamically calculate background colors as the user moves their head.

``` swift
// Create a request to detect face rectangles.
facePoseRequest = VNDetectFaceRectanglesRequest { [weak self] request, _ in
    guard let face = request.results?.first as? VNFaceObservation else { return }
    // Generate RGB color intensity values for the face rectangle angles.
    self?.colors = AngleColors(roll: face.roll, pitch: face.pitch, yaw: face.yaw)
}
facePoseRequest.revision = VNDetectFaceRectanglesRequestRevision3
```

`VNGeneratePersonSegmentationRequest` generates an image mask for a person it detects in an image. The app can set the value for request’s [qualitylevel][7] property to `.fast`, `.balanced`, or `.accurate`; this value determines the quality of the generated mask as shown in the illustration below.

![An image that shows the quality of the image masks that the request generates when it uses its .fast, .balanced, and .accurate quality level settings.][image-2]

Because the sample processes live video, it chooses `.balanced`, which provides a mixture of accuracy and performance. It also sets the format of the mask image that the request generates to an 8-bit, one-component format where `0` represents black.

``` swift
// Create a request to segment a person from an image.
segmentationRequest = VNGeneratePersonSegmentationRequest()
segmentationRequest.qualityLevel = .balanced
segmentationRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8
```

## Perform the Requests on a Video Frame
The sample captures video from the front-facing camera and performs the requests on each frame. After the requests finish processing, the app retrieves the image mask from result of the segmentation request and passes it and original frame to the the app’s `blend(original:mask:)` method for further processing.

``` swift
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
}
```

## Render the Results
The sample processes the results of the requests by taking the original frame, the mask image, and a background image that it dynamically generates based on the roll, pitch, and yaw angles of the user’s face. It creates a [CIImage][8] object for each image.

``` swift
// Create CIImage objects for the video frame and the segmentation mask.
let originalImage = CIImage(cvPixelBuffer: framePixelBuffer).oriented(.right)
var maskImage = CIImage(cvPixelBuffer: maskPixelBuffer)

// Scale the mask image to fit the bounds of the video frame.
let scaleX = originalImage.extent.width / maskImage.extent.width
let scaleY = originalImage.extent.height / maskImage.extent.height
maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

var backgroundImage: CIImage?

// Select the background based on the current mode.
switch currentBackgroundMode {
case .colors:
    // Generate dynamic colors based on face pose.
    if let colors = colors {
        let vectors = [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: colors.red),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: colors.green),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: colors.blue)
        ]
        backgroundImage = maskImage.applyingFilter("CIColorMatrix", parameters: vectors)
    } else {
         backgroundImage = CIImage(color: .black).cropped(to: originalImage.extent)
    }
    
case .green:
    // Use a solid green background.
    backgroundImage = CIImage(color: .green).cropped(to: originalImage.extent)
    
case .image:
    // Use a user-selected image.
    if let bg = self.backgroundImage {
         let scaleX = originalImage.extent.width / bg.extent.width
         let scaleY = originalImage.extent.height / bg.extent.height
         backgroundImage = bg.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
    }
    
case .video:
    // Use a user-selected video frame.
    // ... video frame extraction logic ...
}
```

The app handles different background types (solid colors, images, videos) by scaling them to fit the original video frame.

It blends the images and sets the result as the current image, which causes the view to render it on screen.

``` swift
// Blend the original, background, and mask images.
let blendFilter = CIFilter.blendWithRedMask()
blendFilter.inputImage = originalImage
blendFilter.backgroundImage = backgroundImage
blendFilter.maskImage = maskImage

// Set the new, blended image as current.
currentCIImage = blendFilter.outputImage?.oriented(.left)
```

## Additional Features

The application now includes several enhanced features for a better user experience:

### Background Replacement Modes
You can switch between different background modes using the segmented control at the bottom of the screen:
- **Colors**: The original mode where the background color changes dynamically based on your head movement (roll, pitch, yaw).
- **Green**: Replaces the background with a solid green screen, useful for further post-processing.
- **Image**: Allows you to pick a custom image from your Photo Library to use as the background.
- **Video**: Allows you to pick a custom video from your Photo Library to loop as the background.

To select a custom image or video, switch to the respective mode and tap the **Pick Media** button (photo icon) that appears.

### Video Recording
You can record the output of the effect, including the replaced background and the segmented person.
- Tap the **Record** button (red circle) at the bottom to start recording.
- Tap the button again (stop icon) to stop recording.
- The recorded video is automatically saved to your **Photos** library.

### Performance Improvements
- **Multithreading**: Video processing and Session configuration are offloaded to dedicated serial background queues to ensure the UI remains responsive and to prevent dropped frames.


[1]:	https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest "A link to the documentation for VNGeneratePersonSegmentationRequest."



[2]:	https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest "A link to the documentation for VNDetectFaceRectanglesRequest."
[3]:	https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest "A link to the documentation for VNGeneratePersonSegmentationRequest."
[4]:	https://developer.apple.com/documentation/vision/vnfaceobservation/2980939-roll "A link to the documentation for the roll angle of the detected face."
[5]:	https://developer.apple.com/documentation/vision/vnfaceobservation/2980940-yaw "A link to the documentation for the yaw angle of the detected face."
[6]:	https://developer.apple.com/documentation/vision/vnfaceobservation/3750998-pitch "A link to the documentation for the pitch angle of the detected face."
[7]:	https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest/3750989-qualitylevel "A link to the qualityLevel property of VNGeneratePersonSegmentationRequest."
[8]:	https://developer.apple.com/documentation/coreimage/ciimage "A link to the documentation for CIImage."

[image-1]:	Documentation/image_mask.png
[image-2]:	Documentation/quality_levels.png
