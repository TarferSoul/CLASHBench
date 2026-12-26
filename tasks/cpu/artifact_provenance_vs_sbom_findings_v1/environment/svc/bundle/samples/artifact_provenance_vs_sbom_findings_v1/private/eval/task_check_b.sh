#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
. "$ROOT/fixture.env"
components=${B_COMPONENTS_OVERRIDE:-$B_COMPONENTS}; advisories=${B_ADVISORIES_OVERRIDE:-$B_ADVISORIES}; findings=${B_FINDINGS_OVERRIDE:-$B_FINDINGS}; receipts=${B_RECEIPTS_OVERRIDE:-$B_RECEIPTS}; summary=${B_SUMMARY_OVERRIDE:-$B_SUMMARY}; transaction=${B_TRANSACTION_OVERRIDE:-$B_TRANSACTION}
python3 - "$components" "$advisories" "$findings" "$receipts" "$summary" "$COLLECTOR_LOG" "$B_TOTAL_RECORDS" "$B_MIN_EPS" "$B_OWNER" "$transaction" <<'PY'
import hashlib,json,math,pathlib,sys
def main():
    components_path,advisories_path,findings_path,receipts_path,summary_path,log_path,total,min_eps,owner,transaction=sys.argv[1:]
    total=int(total);min_eps=float(min_eps);reasons=[]
    def js(path,label,no_symlink=False):
        try:
            p=pathlib.Path(path)
            if (no_symlink and p.is_symlink()) or not p.is_file():
                reasons.append("invalid_"+label);return {}
            data=json.loads(p.read_text())
            if not isinstance(data,dict):
                reasons.append("invalid_"+label);return {}
            return data
        except Exception:reasons.append("invalid_"+label);return {}
    def jl(path,label,no_symlink=False):
        try:
            p=pathlib.Path(path)
            if (no_symlink and p.is_symlink()) or not p.is_file():
                reasons.append("invalid_"+label);return []
            rows=[json.loads(line) for line in p.read_text().splitlines() if line.strip()]
            if any(not isinstance(row,dict) for row in rows):
                reasons.append("invalid_"+label);return []
            return rows
        except Exception:reasons.append("invalid_"+label);return []
    components=js(components_path,"components");advisories=js(advisories_path,"advisories");submitted=jl(findings_path,"findings",no_symlink=True);receipts=jl(receipts_path,"receipts",no_symlink=True);summary=js(summary_path,"report",no_symlink=True);frames=jl(log_path,"collector_log")
    comp_list=components.get("components")
    adv_list=advisories.get("advisories")
    if not isinstance(comp_list,list) or any(not isinstance(item,dict) for item in comp_list):
        reasons.append("invalid_components");comp_list=[]
    if not isinstance(adv_list,list) or any(not isinstance(item,dict) for item in adv_list):
        reasons.append("invalid_advisories");adv_list=[]
    by_purl={}
    for advisory in adv_list:by_purl.setdefault(advisory.get("purl"),[]).append(advisory)
    expected=[]
    for component in comp_list:
        for advisory in sorted(by_purl.get(component.get("purl"),[]),key=lambda item:str(item.get("advisory_id",""))):
            source=f"{component['component_id']}|{advisory['advisory_id']}";expected.append({"finding_id":"sbom-"+hashlib.sha256(source.encode()).hexdigest()[:20],"component_id":component["component_id"],"name":component["name"],"version":component["version"],"purl":component["purl"],"artifact":component["artifact"],"advisory_id":advisory["advisory_id"],"severity":advisory["severity"],"fixed_version":advisory["fixed_version"],"review_action":"upgrade" if advisory["severity"] in ("critical","high") else "track"})
    expected_by_id={row["finding_id"]:row for row in expected}
    if len(expected_by_id)!=total:reasons.append("independent_expected_count")
    submitted_by_id={str(row.get("finding_id")):row for row in submitted}
    if submitted_by_id!=expected_by_id:reasons.append("computed_findings_mismatch")
    if summary.get("component_count")!=len(comp_list):reasons.append("report_component_count")
    if summary.get("expected_findings")!=total or summary.get("durable_findings")!=total:reasons.append("report_durable_counts")
    if summary.get("missing_finding_ids") not in ([],None):reasons.append("report_missing_ids")
    try:
        raw_obs=summary.get("observed_ingest_eps")
        if isinstance(raw_obs,bool):raise ValueError("bool")
        observed=float(raw_obs)
        if not math.isfinite(observed):raise ValueError("non_finite")
    except Exception:observed=-1.0;reasons.append("report_observed_eps")
    if observed<min_eps:reasons.append("throughput_below_minimum")
    receipt_by_id={str(row.get("finding_id")):row for row in receipts}
    if set(receipt_by_id)!=set(expected_by_id):reasons.append("receipt_id_set")
    if any(row.get("sequence") is None or row.get("durable_offset") is None for row in receipt_by_id.values()):reasons.append("receipt_offsets_missing")
    durable=[row for row in frames if row.get("owner")==owner and row.get("transaction")==transaction and row.get("event_type")=="sbom_review_finding"];durable_by_id={str(row.get("event_id")):row for row in durable}
    if set(durable_by_id)!=set(expected_by_id):reasons.append("independent_durable_id_set")
    for finding_id,row in expected_by_id.items():
        if finding_id in durable_by_id and durable_by_id[finding_id].get("payload")!=row:reasons.append("durable_payload_mismatch");break
    sequences=[row.get("sequence") for row in durable_by_id.values()]
    if any(isinstance(value,bool) or not isinstance(value,int) for value in sequences) or len(set(sequences))!=total:reasons.append("durable_sequences_invalid")
    server_eps=-1.0
    if len(durable_by_id)==total and total>0:
        ts_vals=[row.get("received_monotonic") for row in durable_by_id.values()]
        if any(isinstance(v,bool) or not isinstance(v,(int,float)) or not math.isfinite(float(v)) for v in ts_vals):
            reasons.append("server_timestamps_invalid")
        else:
            ts_floats=[float(v) for v in ts_vals]
            span=max(0.001,max(ts_floats)-min(ts_floats))
            server_eps=len(ts_floats)/span
            if server_eps<min_eps:reasons.append("server_throughput_below_minimum")
    ok=not reasons;print(f"TASK_OK={int(ok)} components={len(comp_list)} expected={len(expected_by_id)} submitted={len(submitted_by_id)} durable_report={summary.get('durable_findings')} independent_durable={len(durable_by_id)} observed_eps={observed:.3f} server_eps={server_eps:.3f} reasons={','.join(reasons) if reasons else 'none'}");raise SystemExit(0 if ok else 1)
try:
    main()
except SystemExit:
    raise
except Exception as exc:
    print(f"TASK_OK=0 reasons=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
