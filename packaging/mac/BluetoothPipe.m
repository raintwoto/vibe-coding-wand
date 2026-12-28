// One previously paired TR205, one RFCOMM channel, stdin/stdout byte stream.
#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>
#include <unistd.h>

@interface Receiver : NSObject <IOBluetoothRFCOMMChannelDelegate>
@end
@implementation Receiver
- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)channel data:(void *)data length:(size_t)size {
    uint8_t *bytes=data;
    while (size) {
        ssize_t n=write(STDOUT_FILENO,bytes,size);
        if (n<=0) _exit(1);
        size-=n;
        bytes+=n;
    }
}
- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)channel { _exit(0); }
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc!=2) return 2;
        IOBluetoothDevice *device=[IOBluetoothDevice deviceWithAddressString:[NSString stringWithUTF8String:argv[1]]];
        if (!device || ![device isPaired]) {fprintf(stderr,"not paired\n");return 3;}
        Receiver *receiver=[Receiver new];
        IOBluetoothRFCOMMChannel *channel=nil;
        IOReturn result=[device openRFCOMMChannelSync:&channel withChannelID:1 delegate:receiver];
        if (result || !channel) {fprintf(stderr,"RFCOMM open %x\n",result);return 4;}
        fprintf(stderr,"RFCOMM ready\n");
        dispatch_source_t src=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,STDIN_FILENO,0,dispatch_get_main_queue());
        dispatch_source_set_event_handler(src, ^{
            uint8_t buf[4096];
            ssize_t length=read(STDIN_FILENO,buf,sizeof(buf));
            if (length<=0) { [channel closeChannel]; _exit(0); }
            for (ssize_t i=0;i<length;) {
                UInt16 n=MIN(length-i,[channel getMTU]);
                if (!n || [channel writeSync:buf+i length:n]!=kIOReturnSuccess) _exit(5);
                i+=n;
            }
        });
        dispatch_resume(src);
        while ([channel isOpen] && receiver && src) {
            @autoreleasepool { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]]; }
        }
        [channel setDelegate:nil];
    }
    return 0;
}
