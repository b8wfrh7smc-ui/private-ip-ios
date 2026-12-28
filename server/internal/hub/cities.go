package hub

import "sort"

type city struct {
	Short, Region string
	Lat, Lon      float64
}

// cities is what the admin can pick from. Add a line to offer another one.
var cities = map[string]city{
	"New York":    {"New York", "United States", 40.71, -74.01},
	"Los Angeles": {"L.A.", "United States", 34.05, -118.24},
	"Chicago":     {"Chicago", "United States", 41.88, -87.63},
	"Dallas":      {"Dallas", "United States", 32.78, -96.80},
	"Miami":       {"Miami", "United States", 25.76, -80.19},
	"Toronto":     {"Toronto", "Canada", 43.65, -79.38},
	"Montreal":    {"Montreal", "Canada", 45.50, -73.57},
	"London":      {"London", "Europe", 51.51, -0.13},
	"Amsterdam":   {"Amsterdam", "Europe", 52.37, 4.90},
	"Frankfurt":   {"Frankfurt", "Europe", 50.11, 8.68},
	"Paris":       {"Paris", "Europe", 48.86, 2.35},
	"Madrid":      {"Madrid", "Europe", 40.42, -3.70},
	"Stockholm":   {"Stockholm", "Europe", 59.33, 18.07},
	"Singapore":   {"Singapore", "Asia", 1.35, 103.82},
}

func cityNames() []string {
	out := make([]string, 0, len(cities))
	for n := range cities {
		out = append(out, n)
	}
	sort.Strings(out)
	return out
}
