// libFuzzer harness for dg's slicing-criteria parser (llvm-slicer's -sc and -c strings).
//
// The input is the criteria string. It is resolved against a small fixed module through
// getSlicingCriteriaValues, the function llvm-slicer calls first, once as the new-style (-sc) and
// once as the legacy (-c) criteria. The module is parsed once and is not modified by the lookups.
#include <cstdint>
#include <memory>
#include <string>

#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/IRReader/IRReader.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/SourceMgr.h>

#include "dg/tools/llvm-slicer-opts.h"

static const char *kModule = R"IR(
@g = global i32 0, align 4

declare void @__assert_fail()
declare i32 @bar(i32)

define i32 @foo(i32 %a, i32* %p) !dbg !10 {
entry:
  %c = icmp sgt i32 %a, 0, !dbg !20
  br i1 %c, label %then, label %else, !dbg !21
then:
  store i32 %a, i32* %p, align 4, !dbg !22
  %r = call i32 @bar(i32 %a), !dbg !23
  br label %end, !dbg !24
else:
  call void @__assert_fail(), !dbg !25
  br label %end, !dbg !26
end:
  %v = load i32, i32* %p, align 4, !dbg !27
  ret i32 %v, !dbg !28
}

define i32 @main() !dbg !11 {
entry:
  %x = alloca i32, align 4, !dbg !30
  store i32 1, i32* %x, align 4, !dbg !31
  %r = call i32 @foo(i32 1, i32* %x), !dbg !32
  store i32 %r, i32* @g, align 4, !dbg !33
  ret i32 0, !dbg !34
}

!llvm.dbg.cu = !{!0}
!llvm.module.flags = !{!3}
!0 = distinct !DICompileUnit(language: DW_LANG_C99, file: !1, producer: "fixed", isOptimized: false, runtimeVersion: 0, emissionKind: FullDebug)
!1 = !DIFile(filename: "test.c", directory: "/tmp")
!2 = !{}
!3 = !{i32 2, !"Debug Info Version", i32 3}
!9 = !DISubroutineType(types: !2)
!10 = distinct !DISubprogram(name: "foo", scope: !1, file: !1, line: 3, type: !9, scopeLine: 3, spFlags: DISPFlagDefinition, unit: !0, retainedNodes: !2)
!11 = distinct !DISubprogram(name: "main", scope: !1, file: !1, line: 12, type: !9, scopeLine: 12, spFlags: DISPFlagDefinition, unit: !0, retainedNodes: !2)
!20 = !DILocation(line: 4, column: 1, scope: !10)
!21 = !DILocation(line: 5, column: 1, scope: !10)
!22 = !DILocation(line: 6, column: 1, scope: !10)
!23 = !DILocation(line: 7, column: 1, scope: !10)
!24 = !DILocation(line: 8, column: 1, scope: !10)
!25 = !DILocation(line: 9, column: 1, scope: !10)
!26 = !DILocation(line: 10, column: 1, scope: !10)
!27 = !DILocation(line: 11, column: 1, scope: !10)
!28 = !DILocation(line: 12, column: 1, scope: !10)
!30 = !DILocation(line: 13, column: 1, scope: !11)
!31 = !DILocation(line: 14, column: 1, scope: !11)
!32 = !DILocation(line: 15, column: 1, scope: !11)
!33 = !DILocation(line: 16, column: 1, scope: !11)
!34 = !DILocation(line: 17, column: 1, scope: !11)
)IR";

static llvm::LLVMContext *Ctx;
static llvm::Module *M;

extern "C" int LLVMFuzzerInitialize(int *, char ***) {
    Ctx = new llvm::LLVMContext();
    llvm::SMDiagnostic smd;
    auto buf = llvm::MemoryBuffer::getMemBuffer(kModule, "fixed");
    M = llvm::parseIR(buf->getMemBufferRef(), smd, *Ctx).release();
    return M ? 0 : 1;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    std::string crit(reinterpret_cast<const char *>(data), size);
    getSlicingCriteriaValues(*M, crit, "", "", false);
    getSlicingCriteriaValues(*M, "", crit, "", false);
    getSlicingCriteriaValues(*M, "", crit, "", true);
    return 0;
}
