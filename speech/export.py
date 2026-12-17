"""Makes the model files dictate reads: encoder.onnx, advance.onnx and vocab.json.

The model is GigaAM multilingual v2 (RNN-T) from Salute. Run it once, in a venv of its own:

    python -m venv /tmp/gigaam && /tmp/gigaam/bin/pip install gigaam onnx onnxruntime sentencepiece
    /tmp/gigaam/bin/python -I speech/export.py ~/.cache/brb/speech

The encoder is quantized to int8 (MatMul and Gemm only, which keeps the accuracy), then saved
already optimized, so dictate loads it in a second. install/kit.sh takes the folder from
$BRB_SPEECH, ~/.cache/brb/speech by default.
"""

import json
import os
import shutil
import sys
import tempfile

import gigaam
import onnx
import onnxruntime as rt
from onnxruntime.quantization import QuantType, quantize_dynamic
from sentencepiece import SentencePieceProcessor

NAME = "multilingual_v2_rnnt"


def main(out: str) -> None:
    os.makedirs(out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="brb-speech-")
    try:
        model = gigaam.load_model(NAME, device="cpu", language="auto", download_root=os.path.join(work, "download"))
        model.float().to_onnx(work)

        # the encoder: over 2 GB as float32, so it goes through a file with its weights outside
        encoder = onnx.load(os.path.join(work, f"{NAME}_encoder.onnx"))
        onnx.save(encoder, os.path.join(work, "enc32.onnx"), save_as_external_data=True,
                  all_tensors_to_one_file=True, location="enc32.data")
        quantize_dynamic(os.path.join(work, "enc32.onnx"), os.path.join(work, "enc8.onnx"),
                         weight_type=QuantType.QInt8, op_types_to_quantize=["MatMul", "Gemm"],
                         per_channel=False, extra_options={"MatMulConstBOnly": True})
        options = rt.SessionOptions()
        options.graph_optimization_level = rt.GraphOptimizationLevel.ORT_ENABLE_EXTENDED
        options.optimized_model_filepath = os.path.join(out, "encoder.onnx")
        options.log_severity_level = 3
        rt.InferenceSession(os.path.join(work, "enc8.onnx"), options, providers=["CPUExecutionProvider"])

        # one step of the decoder and joiner together
        shutil.copy(os.path.join(work, f"{NAME}_advance.onnx"), os.path.join(out, "advance.onnx"))

        pieces = SentencePieceProcessor()
        pieces.load(os.path.join(work, f"{NAME}_e2e_tokenizer.model"))
        with open(os.path.join(out, "vocab.json"), "w", encoding="utf-8") as f:
            json.dump([pieces.IdToPiece(i) for i in range(len(pieces))], f, ensure_ascii=False)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("written to", out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/.cache/brb/speech"))
