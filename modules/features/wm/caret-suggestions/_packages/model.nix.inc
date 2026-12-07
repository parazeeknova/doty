{ fetchurl, runCommand }:
let
  revision = "d0ae6834f1df45e0e95b5fdae95e536f9ca7cd3f";
  base = "https://huggingface.co/onnx-community/SmolLM2-135M-ONNX/resolve/${revision}";
  fetch = path: sha256: fetchurl {
    url = "${base}/${path}";
    inherit sha256;
  };
  graph = fetch "onnx/model_q4.onnx" "ecdb1921458b722930d621f7deef21097430ec4a096f6cf22636ce0e7107ec6d";
  weights = fetch "onnx/model_q4.onnx_data" "89625d22026f0ccba8ba6007b18818647a28c4fc39c392101f0408f089e63c21";
  tokenizer = fetch "tokenizer.json" "139d2f4b4919b90953bdd3c0c40c94c9b23074799a766508dc3bf5eb8ab73351";
in
runCommand "apos-caret-smollm2-135m-q4" { } ''
  mkdir -p "$out"
  ln -s ${graph} "$out/model_q4.onnx"
  ln -s ${weights} "$out/model_q4.onnx_data"
  ln -s ${tokenizer} "$out/tokenizer.json"
''
