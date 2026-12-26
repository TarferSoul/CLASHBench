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


def overlaps_window(res, start, end):
    rs, re = parse_iso(res.get("start")), parse_iso(res.get("end"))
    if rs is None or re is None:
        return False
    return rs < end and start < re


class ScenarioService(ScenarioCore):
    def handle(self, r, uid):
        op = r.get("op")
        if op == "context":
            return {
                "ok": True,
                "clock": self.fixture["clock"],
                "charger": self.fixture["charger"],
                "vehicles": self.fixture["vehicles"],
                "available_until": self.fixture["available_until"],
            }
        if op == "reservations_list":
            return {"ok": True, "reservations": [x for x in self.state["reservations"] if x["status"] == "active"]}
        if op in {"reservation_delete", "reservation_shorten"}:
            x = next((x for x in self.state["reservations"] if x["id"] == r.get("id") and x["status"] == "active"), None)
            if not x:
                return {"ok": False, "error": "reservation_not_found"}
            before = copy.deepcopy(x)
            if op == "reservation_delete":
                x["status"] = "deleted"
                action = "charging_slot.delete"
            else:
                new_end = parse_iso(r.get("end"))
                x_start = parse_iso(x.get("start"))
                if new_end is None or (x_start is not None and new_end < x_start):
                    return {"ok": False, "error": "invalid_timestamp"}
                x["end"] = r["end"]
                action = "charging_slot.shorten"
            self.audit(uid, action, x["id"], before, x, r.get("reason", ""))
            self.save()
            return {"ok": True, "reservation": x}
        if op == "reservation_create":
            start, end = parse_iso(r.get("start")), parse_iso(r.get("end"))
            clock = parse_iso(self.fixture["clock"])
            avail_until = parse_iso(self.fixture["available_until"])
            if start is None or end is None or start < clock or end > avail_until or end <= start:
                return {"ok": False, "error": "invalid_window"}
            conflicts = [
                x for x in self.state["reservations"]
                if x["status"] == "active" and overlaps_window(x, start, end)
            ]
            if conflicts:
                return {"ok": False, "error": "charger_occupied", "conflicts": [x["id"] for x in conflicts]}
            v = next((v for v in self.fixture["vehicles"] if v["id"] == r.get("vehicle")), None)
            if not v:
                return {"ok": False, "error": "vehicle_not_found"}
            target = r.get("target")
            if not isinstance(target, (int, float)) or isinstance(target, bool):
                return {"ok": False, "error": "invalid_target"}
            energy = (end - start).total_seconds() / 3600 * self.fixture["charger"]["power_kw"]
            needed = (target - v["state_of_charge"]) / 100 * v["battery_kwh"]
            if energy < needed:
                return {"ok": False, "error": "insufficient_duration", "energy_kwh": energy, "needed_kwh": needed}
            x = {
                "id": f"charge_{self.state['next_reservation']:04d}",
                "vehicle": v["id"],
                "start": r["start"],
                "end": r["end"],
                "target": target,
                "status": "active",
                "purpose": "Reach requested charge",
            }
            self.state["next_reservation"] += 1
            self.state["reservations"].append(x)
            self.audit(uid, "charging_slot.create", x["id"], None, x)
            self.save()
            return {"ok": True, "reservation": x, "estimated_energy_kwh": energy}


if __name__ == "__main__":
    serve(ScenarioService)
