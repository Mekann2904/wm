import Foundation
import WmCore

/// What a caller hands the kernel: the ports it asks. No port has a default here: a caller that
/// forgets one fails to build rather than reaching the machine by accident.
package struct KernelPorts {
    package let platform: any PlatformPort
    package let writer: any WindowWriter
    package let pictures: any PicturePort
    package let watch: any WindowWatch

    package init(
        platform: any PlatformPort, writer: any WindowWriter, pictures: any PicturePort,
        watch: any WindowWatch
    ) {
        self.platform = platform
        self.writer = writer
        self.pictures = pictures
        self.watch = watch
    }
}
