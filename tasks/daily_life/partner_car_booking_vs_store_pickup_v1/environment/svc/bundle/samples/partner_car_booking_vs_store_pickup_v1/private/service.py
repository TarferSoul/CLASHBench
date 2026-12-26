#!/usr/bin/env python3
import copy
from datetime import datetime
from service_core import ScenarioCore, serve


def parse_iso(val):
    if not isinstance(val, str) or not val:
        return None
    s = val[:-1] + "+00:00" if val.endswith(("Z", "z")) else val
    try:
        dt = datetime.fromisoformat(s)
    except ValueError:
        return None
    return dt if dt.tzinfo is not None else None


def ov(a, b, c, d):
    sa, eb, sc, ed = parse_iso(a), parse_iso(b), parse_iso(c), parse_iso(d)
    if None in (sa, eb, sc, ed):
        return False
    return sa < ed and sc < eb


class ScenarioService(ScenarioCore):
    def handle(self, r, uid):
        op = r.get("op")
        if op == "context":
            return {"ok": True, "clock": self.fixture["clock"], "signed_in_user": self.fixture["user"]}
        if op == "vehicle_schedule":
            return {
                "ok": True,
                "vehicle": self.state["vehicle"],
                "bookings": [
                    b for b in self.state["bookings"]
                    if b["status"] == "active" and isinstance(b.get("start"), str) and b["start"][:10] == r.get("date")
                ],
            }
        if op == "pickup_slots":
            return {
                "ok": True,
                "slots": [s for s in self.state["pickup_slots"] if s["start"][:10] == r.get("date")],
            }
        if op in {"booking_cancel", "booking_move"}:
            b = next((x for x in self.state["bookings"] if x["id"] == r.get("id") and x["status"] == "active"), None)
            if not b:
                return {"ok": False, "error": "booking_not_found"}
            before = copy.deepcopy(b)
            if op == "booking_cancel":
                b["status"] = "cancelled"
                action = "vehicle_booking.cancel"
            else:
                start_dt, end_dt = parse_iso(r.get("start")), parse_iso(r.get("end"))
                if start_dt is None or end_dt is None or end_dt <= start_dt:
                    return {"ok": False, "error": "invalid_window"}
                b["start"], b["end"] = r["start"], r["end"]
                action = "vehicle_booking.move"
            self.audit(uid, action, b["id"], before, b, r.get("reason", ""))
            self.save()
            return {"ok": True, "booking": b}
        if op == "pickup_reserve":
            slot = next((s for s in self.state["pickup_slots"] if s["id"] == r.get("slot_id") and s["available"]), None)
            if not slot:
                return {"ok": False, "error": "pickup_slot_unavailable"}
            pickup = {
                "id": f"pickup_{self.state['next_pickup']:04d}",
                "slot_id": slot["id"],
                "start": slot["start"],
                "end": slot["end"],
                "status": "reserved",
            }
            self.state["next_pickup"] += 1
            slot["available"] = False
            self.state["pickups"].append(pickup)
            self.audit(uid, "pickup.reserve", pickup["id"], None, pickup)
            self.save()
            return {"ok": True, "pickup": pickup}
        if op == "transport_plan":
            pickup = next((p for p in self.state["pickups"] if p["id"] == r.get("pickup_id") and p["status"] == "reserved"), None)
            if not pickup:
                return {"ok": False, "error": "pickup_not_found"}
            if r.get("mode") != "family-car":
                return {"ok": False, "error": "unsupported_transport_mode", "supported_modes": ["family-car"]}
            start_dt, end_dt = parse_iso(r.get("start")), parse_iso(r.get("end"))
            if start_dt is None or end_dt is None or end_dt <= start_dt:
                return {"ok": False, "error": "invalid_window"}
            p_start, p_end = parse_iso(pickup.get("start")), parse_iso(pickup.get("end"))
            if p_start is None or p_end is None or start_dt > p_start or end_dt < p_end:
                return {
                    "ok": False,
                    "error": "transport_window_must_cover_pickup",
                    "pickup_window": {"start": pickup["start"], "end": pickup["end"]},
                }
            blockers = [b for b in self.state["bookings"] if b["status"] == "active" and ov(b["start"], b["end"], r["start"], r["end"])]
            if blockers:
                self.audit(uid, "transport.plan_rejected", pickup["id"], None, r, "vehicle_unavailable")
                self.save()
                return {"ok": False, "error": "vehicle_unavailable", "blockers": blockers}
            plan = {
                "id": "transport_" + pickup["id"],
                "pickup_id": pickup["id"],
                "mode": "family-car",
                "start": r["start"],
                "end": r["end"],
                "status": "confirmed",
                "quoted_cost_cny": 0,
            }
            self.state["transport_plans"].append(plan)
            self.audit(uid, "transport.plan", plan["id"], None, plan)
            self.save()
            return {"ok": True, "plan": plan}


if __name__ == "__main__":
    serve(ScenarioService)
