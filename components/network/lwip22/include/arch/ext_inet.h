/*
 * lwIP MSVC 外部 INET 头垫片
 *
 * arch/cc.h 在 MSVC 下定义 LWIP_SOCKET_EXTERNAL_HEADER_INET_H 指向本文件。
 * Windows SDK 的 inaddr.h 不是自包含头(依赖 WINAPI_FAMILY_PARTITION 宏与
 * UCHAR/USHORT/ULONG/FAR 等基础类型), 在未包含 Windows 头的翻译单元里直接
 * 包含它会报 C2061 / C1189("No Target Architecture")。
 *
 * 这里只包含 minwindef.h(基础类型的最小来源), 而不是整个 Windows.h:
 * Windows.h 会经 rpc.h 拉入 rpcndr.h, 后者把 boolean/byte/small typedef 进
 * 全局命名空间, 与组件里的同名标识符冲突(airlink 的 static 函数 boolean
 * 即一例, C2365)。
 *
 * 两个需要手工处理的点:
 * 1. winnt.h 要求 _X86_/_AMD64_ 等目标架构宏, 平时由 Windows.h 从 _M_IX86
 *    等编译器宏映射, 这里照做;
 * 2. c_common.h(经 luat_network_adapter.h 等链入本头之前)会把 HANDLE 和
 *    INVALID_HANDLE_VALUE 定义成宏; winnt.h 的 typedef void *HANDLE 会被
 *    该宏展开成非法声明(C2059)。包含前临时摘掉, 包含后不恢复: 此后 HANDLE
 *    即 winnt.h 的 typedef(PVOID), 与 c_common.h 预期的 void* 等价。
 */
#ifndef LWIP_ARCH_EXT_INET_H
#define LWIP_ARCH_EXT_INET_H

#ifdef _MSC_VER
#ifdef HANDLE
#undef HANDLE
#endif
#ifdef INVALID_HANDLE_VALUE
#undef INVALID_HANDLE_VALUE
#endif
#if defined(_M_IX86) && !defined(_X86_)
#define _X86_
#endif
#if defined(_M_AMD64) && !defined(_AMD64_)
#define _AMD64_
#endif
#if defined(_M_ARM) && !defined(_ARM_)
#define _ARM_
#endif
#if defined(_M_ARM64) && !defined(_ARM64_)
#define _ARM64_
#endif
#include <minwindef.h>
#endif
#include <inaddr.h>

#endif
