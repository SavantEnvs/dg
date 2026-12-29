%struct.S = type { i32, i32* }
declare i8* @malloc(i64)
declare void @llvm.memcpy.p0i8.p0i8.i64(i8*, i8*, i64, i1)
declare void @__assert_fail()
declare void @crit(i32)
@fp = global void (i32)* @crit, align 8

define i32 @helper(%struct.S* %s) {
entry:
  %f = getelementptr inbounds %struct.S, %struct.S* %s, i32 0, i32 0
  %v = load i32, i32* %f, align 4
  %c = icmp eq i32 %v, 0
  br i1 %c, label %bad, label %ok
bad:
  call void @__assert_fail()
  unreachable
ok:
  ret i32 %v
}

define i32 @main() {
entry:
  %m = call i8* @malloc(i64 16)
  %s = bitcast i8* %m to %struct.S*
  %f0 = getelementptr inbounds %struct.S, %struct.S* %s, i32 0, i32 0
  store i32 5, i32* %f0, align 4
  %f1 = getelementptr inbounds %struct.S, %struct.S* %s, i32 0, i32 1
  store i32* %f0, i32** %f1, align 8
  %d = alloca %struct.S, align 8
  %dm = bitcast %struct.S* %d to i8*
  call void @llvm.memcpy.p0i8.p0i8.i64(i8* %dm, i8* %m, i64 16, i1 false)
  %r = call i32 @helper(%struct.S* %d)
  %p = load void (i32)*, void (i32)** @fp, align 8
  call void %p(i32 %r)
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %n, %loop ]
  %n = add nsw i32 %i, 1
  %t = icmp slt i32 %n, 10
  br i1 %t, label %loop, label %out
out:
  ret i32 0
}
