// libFuzzer harness for dg's llvm-slicer pipeline, in process.
//
// Mirrors tools/llvm-slicer.cpp main() minus the command line and the output file:
// parse LLVM IR (text or bitcode) -> remove unused -> cut off diverging paths -> build the
// dependence graph (pointer analysis, data dependence, control dependence) -> find the slicing
// criteria -> mark -> slice -> clean -> verify -> write bitcode to memory.
//
// Input: 1 configuration byte, then the IR. The byte picks the pointer analysis, the control
// dependence algorithm, the slicing direction and the criterion (bits 6-7); it is consumed as data, nothing is
// stamped on the IR. Input that is not parseable IR, or that fails the LLVM verifier, is rejected
// (-1): dg's contract (like llvm-slicer's, which is run on clang output) is verified IR.
#include <cstdint>
#include <map>
#include <memory>
#include <set>
#include <string>

#include <llvm/Bitcode/BitcodeWriter.h>
#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/Verifier.h>
#include <llvm/IRReader/IRReader.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/SourceMgr.h>
#include <llvm/Support/raw_ostream.h>

#include "dg/tools/llvm-slicer-preprocess.h"
#include "dg/tools/llvm-slicer.h"

using CDAlg = dg::ControlDependenceAnalysisOptions::CDAlgorithm;

static const char *const kCriteria[] = {"ret", "crit", "main",
                                        "__assert_fail"};
// the algorithms LLVMDependenceGraph::computeControlDependencies supports (it abort()s on the rest,
// lib/llvm/LLVMDependenceGraph.cpp; those are fuzzed through the CDA library instead)
static const CDAlg kCDA[] = {CDAlg::STANDARD, CDAlg::NTSCD_LEGACY,
                             CDAlg::NTSCD2, CDAlg::NTSCD,
                             CDAlg::NTSCD_RANGANATH};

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
    if (!M || llvm::verifyModule(*M))
        return -1;

    // dg keeps every function's dependence graph in a process-global map that no graph removes
    // itself from (lib/llvm/LLVMDependenceGraph.cpp `constructedFunctions`, exposed read-only through
    // getConstructedFunctions()). The tools build one graph per process; here the previous
    // input's graphs are gone, so empty the map or it holds dangling pointers into them.
    const_cast<std::map<llvm::Value *, dg::LLVMDependenceGraph *> &>(
            dg::getConstructedFunctions())
            .clear();

    SlicerOptions options;
    options.dgOptions.entryFunction = "main";
    options.dgOptions.PTAOptions.entryFunction = "main";
    options.dgOptions.DDAOptions.entryFunction = "main";
    switch (cfg & 3) {
    case 0:
    case 1:
        options.dgOptions.PTAOptions.analysisType =
                dg::LLVMPointerAnalysisOptions::AnalysisType::fi;
        break;
    case 2:
        options.dgOptions.PTAOptions.analysisType =
                dg::LLVMPointerAnalysisOptions::AnalysisType::fs;
        break;
    default:
        options.dgOptions.PTAOptions.analysisType =
                dg::LLVMPointerAnalysisOptions::AnalysisType::inv;
        break;
    }
    options.dgOptions.CDAOptions.algorithm = kCDA[((cfg >> 2) & 7) % 5];
    options.forwardSlicing = (cfg >> 5) & 1;
    options.legacySlicingCriteria = kCriteria[(cfg >> 6) & 3];

    if (!M->getFunction(options.dgOptions.entryFunction))
        return -1;

    ModuleWriter writer(options, M.get());
    writer.removeUnusedFromModule();

    if (options.cutoffDiverging) {
        auto csvalues = getSlicingCriteriaValues(
                *M, options.slicingCriteria, options.legacySlicingCriteria,
                options.legacySecondarySlicingCriteria,
                options.criteriaAreNextInstr);
        if (csvalues.empty()) {
            ::Slicer slicer(M.get(), options);
            slicer.createEmptyMain();
            return 0;
        }
        if (!dg::llvmdg::cutoffDivergingBranches(
                    *M, options.dgOptions.entryFunction, csvalues))
            return 0;
    }

    ::Slicer slicer(M.get(), options);
    if (!slicer.buildDG())
        return 0;

    std::set<dg::LLVMNode *> criteria_nodes;
    if (!getSlicingCriteriaNodes(slicer.getDG(), options.slicingCriteria,
                                 options.legacySlicingCriteria,
                                 options.legacySecondarySlicingCriteria,
                                 criteria_nodes, options.criteriaAreNextInstr))
        return 0;

    if (criteria_nodes.empty()) {
        slicer.createEmptyMain();
        return 0;
    }

    if (!slicer.mark(criteria_nodes))
        return 0;
    if (!slicer.slice())
        return 0;

    writer.removeUnusedFromModule();
    writer.makeDeclarationsExternal();

    llvm::SmallVector<char, 1024> out;
    llvm::raw_svector_ostream os(out);
    llvm::WriteBitcodeToFile(*M, os);
    return 0;
}
