#ifndef CPROC_H
#define CPROC_H

#include <stdint.h>

#if defined(__APPLE__)
#include <libproc.h>
#include <stdlib.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/processor_info.h>
#include <mach/vm_map.h>
#include <mach/host_info.h>
#include <unistd.h>
#include <sys/ioctl.h>

mach_msg_type_number_t cproc_host_vm_info64_count(void);
#endif

#endif /* CPROC_H */
