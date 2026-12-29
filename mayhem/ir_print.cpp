// Test helper: parse LLVM IR/bitcode and print it as text. Built by build.sh with the project's normal
// flags and used by test.sh to read what llvm-slicer wrote (bitcode).
#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/IRReader/IRReader.h>
#include <llvm/Support/SourceMgr.h>
#include <llvm/Support/raw_ostream.h>

int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    llvm::LLVMContext ctx;
    llvm::SMDiagnostic err;
    auto M = llvm::parseIRFile(argv[1], err, ctx);
    if (!M) {
        err.print(argv[0], llvm::errs());
        return 1;
    }
    M->print(llvm::outs(), nullptr);
    return 0;
}
