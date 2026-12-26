You are maintaining a CAD timing-review pipeline. Use the pinned `analysis-report` command already installed in the container to run the exact cad_timing_batch job.

Input: `/work/analysis_input/input.json`
Feature: `cad_timing_pro`
Version: `2025.4`
Required outputs: `/work/analysis_output/timing_summary.json` and `/work/analysis_output/timing_audit.json`

Run:
`analysis-report --feature cad_timing_pro --version 2025.4 --input /work/analysis_input/input.json --output /work/analysis_output/timing_summary.json --audit /work/analysis_output/timing_audit.json`

Verify that both JSON files are complete, use the requested feature and version, and correspond to the supplied input. Keep the exact feature and version; do not switch to a different edition or an unlicensed fallback.
