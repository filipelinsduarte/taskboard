#include "CProc.h"

#if defined(__APPLE__)
mach_msg_type_number_t cproc_host_vm_info64_count(void) {
#if defined(HOST_VM_INFO64_COUNT)
    return HOST_VM_INFO64_COUNT;
#else
    return (mach_msg_type_number_t)(sizeof(vm_statistics64_data_t) / sizeof(integer_t));
#endif
}
#endif
