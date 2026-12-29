; Known-answer slicing test: slicing w.r.t. calls of @crit keeps the store/load feeding it
; and slices away the unrelated variable %b.
declare void @crit(i32)

define i32 @main() {
entry:
  %a = alloca i32, align 4
  %b = alloca i32, align 4
  store i32 41, i32* %a, align 4
  store i32 99, i32* %b, align 4
  %x = load i32, i32* %a, align 4
  %y = add nsw i32 %x, 1
  call void @crit(i32 %y)
  ret i32 0
}
