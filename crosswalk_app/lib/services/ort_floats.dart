import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:onnxruntime/onnxruntime.dart';
// ignore: implementation_imports
import 'package:onnxruntime/src/bindings/onnxruntime_bindings_generated.dart'
    as bg;

/// T274: float 출력 [N, cols](앞에 1이 붙어도 됨)을 행마다 하나씩의 [Float32List]로 복사한다.
/// `OrtValueTensor.value`는 값마다 num을 만들어 중첩 목록으로 다시 묶어, 차량 모델 출력
/// 32만 개에 폰에서 약 70ms씩 화면 스레드를 막았다. 값은 같다.
/// float 텐서에만 쓴다(형식은 확인하지 않음).
List<Float32List> ortFloatRows(OrtValue value, int cols) {
  final api = OrtEnv.instance.ortApiPtr.ref;
  final info = calloc<Pointer<bg.OrtTensorTypeAndShapeInfo>>();
  final count = calloc<Size>();
  final data = calloc<Pointer<Void>>();
  try {
    OrtStatus.checkOrtStatus(api.GetTensorTypeAndShape.asFunction<
        bg.OrtStatusPtr Function(Pointer<bg.OrtValue>,
            Pointer<Pointer<bg.OrtTensorTypeAndShapeInfo>>)>()(
        value.ptr, info));
    try {
      OrtStatus.checkOrtStatus(api.GetTensorShapeElementCount.asFunction<
          bg.OrtStatusPtr Function(Pointer<bg.OrtTensorTypeAndShapeInfo>,
              Pointer<Size>)>()(info.value, count));
    } finally {
      api.ReleaseTensorTypeAndShapeInfo.asFunction<
          void Function(Pointer<bg.OrtTensorTypeAndShapeInfo>)>()(info.value);
    }
    OrtStatus.checkOrtStatus(api.GetTensorMutableData.asFunction<
        bg.OrtStatusPtr Function(
            Pointer<bg.OrtValue>, Pointer<Pointer<Void>>)>()(value.ptr, data));
    // 텐서가 해제된 뒤에도 쓸 수 있게 복사한다.
    final flat = Float32List.fromList(
        data.value.cast<Float>().asTypedList(count.value));
    return [
      for (int i = 0; i + cols <= flat.length; i += cols)
        Float32List.sublistView(flat, i, i + cols)
    ];
  } finally {
    calloc.free(info);
    calloc.free(count);
    calloc.free(data);
  }
}
