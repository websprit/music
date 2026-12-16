/* iOS exposes fsobj_type_t in sys/attr.h but omits the Darwin vnode type
 * constants used by MoonBit's file status and directory implementations. */
#ifndef MOONPLAY_IOS_VNODE_H
#define MOONPLAY_IOS_VNODE_H
#include <sys/attr.h>
enum { VNON, VREG, VDIR, VBLK, VCHR, VLNK, VSOCK, VFIFO };
#endif
