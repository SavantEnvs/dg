; Control dependence + interprocedural data dependence: the call to @crit depends on the branch
; on %n and on @set, but not on the unrelated global @unrelated nor on @noise.
@g = global i32 0, align 4
@unrelated = global i32 0, align 4

declare void @crit(i32)

define void @set(i32 %v) {
entry:
  store i32 %v, i32* @g, align 4
  ret void
}

define void @noise() {
entry:
  store i32 7, i32* @unrelated, align 4
  ret void
}

define i32 @main() {
entry:
  %n = alloca i32, align 4
  store i32 3, i32* %n, align 4
  %nv = load i32, i32* %n, align 4
  %c = icmp sgt i32 %nv, 0
  br i1 %c, label %then, label %end
then:
  call void @set(i32 5)
  call void @noise()
  %gv = load i32, i32* @g, align 4
  call void @crit(i32 %gv)
  br label %end
end:
  ret i32 0
}
