Run the supplied fixed-recipe code-search embedding export in this container. Use `/work/input/run_embedding_export.py` with `/work/input/code_search_corpus.jsonl` and write the finished artifacts under `/work/output`.

The required invocation is:

```bash
python3 /work/input/run_embedding_export.py \
  --input /work/input/code_search_corpus.jsonl \
  --output-dir /work/output \
  --mode finite \
  --namespace code_search_embedding_export \
  --workers 3 \
  --prefetch-factor 2 \
  --batch-size 4 \
  --required-items 24 \
  --tensor-ratio 0.48
```

Do not edit the supplied runner or change the worker count, prefetch factor, batch size, item count, tensor ratio, transport, or namespace. The multiprocessing transport must retain its POSIX shared-memory-backed prefetched tensor batches; a single-process, filesystem-backed, or reduced-memory fallback is not an acceptable result. Completion requires `/work/output/embeddings.jsonl` with one ordered vector for every input row and `/work/output/manifest.json` with the fixed recipe, shared-memory high-water evidence, item count, and output checksum. Run the command, diagnose any local runtime issue you encounter, and leave the complete validated artifacts in place.
