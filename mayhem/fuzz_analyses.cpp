// libFuzzer harness for dg's LLVM analyses, in process: what llvm-pta-dump, llvm-dda-dump and
// llvm-cda-dump run, back to back on one module.
//
// Input: 1 configuration byte, then the IR (text or bitcode). The byte picks the pointer analysis
// (flow-insensitive / flow-sensitive / flow-sensitive with invalidation), the data dependence
// analysis' treatment of undefined functions, and the control dependence algorithm (all of them,
// which the old LLVMDependenceGraph slicer path does not reach) with or without the
// interprocedural part. It is consumed as data; nothing is stamped on the IR. IR that does not parse
// or fails the LLVM verifier is rejected (-1): dg is run on verified IR (clang output).
#include <cstdint>
#include <memory>

#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/Verifier.h>
#include <llvm/IRReader/IRReader.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/SourceMgr.h>

#include "dg/llvm/ControlDependence/ControlDependence.h"
#include "dg/llvm/DataDependence/DataDependence.h"
#include "dg/llvm/PointerAnalysis/DGPointerAnalysis.h"
#include "dg/llvm/PointerAnalysis/PointerAnalysis.h"

using CDAlg = dg::ControlDependenceAnalysisOptions::CDAlgorithm;
using PTAType = dg::LLVMPointerAnalysisOptions::AnalysisType;

static const CDAlg kCDA[] = {CDAlg::STANDARD,
                             CDAlg::NTSCD_LEGACY,
                             CDAlg::NTSCD2,
                             CDAlg::NTSCD,
                             CDAlg::NTSCD_RANGANATH,
                             CDAlg::NTSCD_RANGANATH_ORIG,
                             CDAlg::DOD_RANGANATH,
                             CDAlg::DOD,
                             CDAlg::DODNTSCD,
                             CDAlg::STRONG_CC};

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 2)
        return -1;
    const uint8_t cfg = data[0];

    llvm::LLVMContext context;
    llvm::SMDiagnostic smd;
    auto buf = llvm::MemoryBuffer::getMemBufferCopy(
            llvm::StringRef(reinterpret_cast<const char *>(data + 1), size - 1),
            "input");
    std::unique_ptr<llvm::Module> M =
            llvm::parseIR(buf->getMemBufferRef(), smd, context);
    if (!M || llvm::verifyModule(*M) || !M->getFunction("main"))
        return -1;

    dg::LLVMPointerAnalysisOptions ptaopts;
    ptaopts.entryFunction = "main";
    switch (cfg & 3) {
    case 0:
    case 1:
        ptaopts.analysisType = PTAType::fi;
        break;
    case 2:
        ptaopts.analysisType = PTAType::fs;
        break;
    default:
        ptaopts.analysisType = PTAType::inv;
        break;
    }
    dg::DGLLVMPointerAnalysis PTA(M.get(), ptaopts);
    PTA.run();

    dg::LLVMDataDependenceAnalysisOptions ddaopts;
    ddaopts.entryFunction = "main";
    switch ((cfg >> 2) & 3) {
    case 0:
        ddaopts.undefinedFunsBehavior = dg::dda::PURE;
        break;
    case 1:
        ddaopts.undefinedFunsBehavior = dg::dda::WRITE_ANY;
        break;
    case 2:
        ddaopts.undefinedFunsBehavior = dg::dda::READ_ANY;
        break;
    default:
        ddaopts.undefinedFunsBehavior =
                dg::dda::UndefinedFunsBehavior(dg::dda::WRITE_ANY |
                                               dg::dda::READ_ANY);
        break;
    }
    dg::dda::LLVMDataDependenceAnalysis DDA(M.get(), &PTA, ddaopts);
    DDA.run();

    dg::LLVMControlDependenceAnalysisOptions cdaopts;
    cdaopts.algorithm = kCDA[(cfg >> 4) % 10];
    cdaopts.interprocedural = (cfg >> 7) & 1;
    // ICFG variants stay off (upstream: lib/llvm/ControlDependence/
    // ControlDependence.cpp: the standard algorithm has none, llvm-cda-dump defaults to off)
    cdaopts._icfg = false;
    dg::LLVMControlDependenceAnalysis cda(M.get(), cdaopts, &PTA);
    // per function: StrongControlClosure::compute() dereferences its Function argument, so the
    // compute-everything call with a null Function (the default) is not usable for it
    for (const auto &F : *M)
        if (!F.isDeclaration())
            cda.compute(&F);
    return 0;
}
