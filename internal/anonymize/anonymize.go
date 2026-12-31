// Package anonymize turns raw participants into a k-anonymous, l-diverse release.
package anonymize

import (
	"fmt"
	"math"
	"onprem_release/internal/model"
	"onprem_release/internal/policy"
	"sort"
	"strings"
)

// Released is one row of the public release. PROVIDED.
// There is NO name and NO phone: direct identifiers never leave the server.
type Released struct {
	AgeRange        string `json:"age_range"`
	Gender          string `json:"gender"`
	PostalPrefix    string `json:"postal_prefix"`
	OccupationGroup string `json:"occupation_group"`
	HealthCondition string `json:"health_condition"`
}

// Report tells the reviewer what the release achieved. PROVIDED.
type Report struct {
	KTarget          int     `json:"k_target"`
	LTarget          int     `json:"l_target"`
	KAchieved        int     `json:"k_achieved"`
	LAchieved        int     `json:"l_achieved"`
	RowsIn           int     `json:"rows_in"`
	RowsOut          int     `json:"rows_out"`
	GroupsKept       int     `json:"groups_kept"`
	GroupsSuppressed int     `json:"groups_suppressed"`
	SuppressedPct    float64 `json:"suppressed_pct"`
}

// TASK R1 — generalize an age into a band of the given width, aligned at 0.
//
//	AgeRange(34, 10) = "30-39"      AgeRange(34, 20) = "20-39"      AgeRange(0, 10) = "0-9"
func AgeRange(age, width int) string {
	if width <= 0 {
		width = 1
	}
	if age < 0 {
		age = 0
	}
	lo := (age / width) * width
	return fmt.Sprintf("%d-%d", lo, lo+width-1)
}

// TASK R2 — keep the first n characters of a postal code and mask the rest with "*".
//
//	PostalPrefix("40257", 3) = "402**"     PostalPrefix("40257", 0) = "*****"
//
// A code that is not longer than n is returned unchanged ("402", 3 -> "402").
func PostalPrefix(code string, n int) string {
	if n < 0 {
		n = 0
	}
	if len(code) <= n {
		return code
	}
	return code[:n] + strings.Repeat("*", len(code)-n)
}

// TASK R3 — map an occupation to its group using the policy map;
// an occupation that is not in the map becomes "other".
func OccupationGroup(occupation string, groups map[string]string) string {
	if g, ok := groups[occupation]; ok {
		return g
	}
	return "other"
}

// TASK R4 — build the release.
//
//  1. Generalize every participant into a Released row using rp.AgeBandWidth,
//     rp.PostalPrefixLen and rp.OccupationGroups (gender and health condition are kept).
//  2. Group the rows that share the same generalized quasi-identifiers
//     (age range, gender, postal prefix, occupation group). The health condition
//     is NOT part of the group key: it is the sensitive attribute.
//  3. Keep a group only if it has at least k rows (k-anonymity) AND at least l
//     DISTINCT health conditions (l-diversity). Otherwise suppress (drop) the whole group.
//  4. Return the kept rows and a Report:
//     KAchieved = size of the smallest kept group, LAchieved = fewest distinct conditions in a kept group,
//     RowsIn / RowsOut, GroupsKept / GroupsSuppressed,
//     SuppressedPct = (RowsIn-RowsOut)/RowsIn*100 rounded to 1 decimal (0 when RowsIn is 0).
//  5. The returned slice is never nil (use []Released{}), and sorted so the result is the same every time.
//
// Hints: a map whose key is a struct, len(), sort.Slice, math.Round.
// Run `go test ./internal/anonymize` until every test passes.
type groupKey struct {
	ageRange, gender, postal, occupation string
}

type group struct {
	rows  []Released
	conds map[string]struct{}
}

func Anonymize(rows []model.Participant, rp policy.ReleasePolicy, k, l int) ([]Released, Report) {
	groups := make(map[groupKey]*group)
	for _, p := range rows {
		rel := Released{
			AgeRange:        AgeRange(p.Age, rp.AgeBandWidth),
			Gender:          p.Gender,
			PostalPrefix:    PostalPrefix(p.PostalCode, rp.PostalPrefixLen),
			OccupationGroup: OccupationGroup(p.Occupation, rp.OccupationGroups),
			HealthCondition: p.HealthCondition,
		}
		key := groupKey{rel.AgeRange, rel.Gender, rel.PostalPrefix, rel.OccupationGroup}
		g := groups[key]
		if g == nil {
			g = &group{conds: make(map[string]struct{})}
			groups[key] = g
		}
		g.rows = append(g.rows, rel)
		g.conds[rel.HealthCondition] = struct{}{}
	}

	out := []Released{}
	rep := Report{KTarget: k, LTarget: l, RowsIn: len(rows)}
	minK, minL := 0, 0
	for _, g := range groups {
		if len(g.rows) >= k && len(g.conds) >= l {
			out = append(out, g.rows...)
			rep.GroupsKept++
			if minK == 0 || len(g.rows) < minK {
				minK = len(g.rows)
			}
			if minL == 0 || len(g.conds) < minL {
				minL = len(g.conds)
			}
		} else {
			rep.GroupsSuppressed++
		}
	}

	// urutan deterministik (iterasi map di Go acak)
	sort.Slice(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if a.AgeRange != b.AgeRange {
			return a.AgeRange < b.AgeRange
		}
		if a.Gender != b.Gender {
			return a.Gender < b.Gender
		}
		if a.PostalPrefix != b.PostalPrefix {
			return a.PostalPrefix < b.PostalPrefix
		}
		if a.OccupationGroup != b.OccupationGroup {
			return a.OccupationGroup < b.OccupationGroup
		}
		return a.HealthCondition < b.HealthCondition
	})

	rep.KAchieved, rep.LAchieved = minK, minL
	rep.RowsOut = len(out)
	if rep.RowsIn > 0 {
		pct := float64(rep.RowsIn-rep.RowsOut) / float64(rep.RowsIn) * 100
		rep.SuppressedPct = math.Round(pct*10) / 10
	}
	return out, rep
}
