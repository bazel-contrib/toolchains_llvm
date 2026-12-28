export module numbers;
import std;

export int total() {
  const std::vector<int> values{20, 22};
  return std::accumulate(values.begin(), values.end(), 0);
}
