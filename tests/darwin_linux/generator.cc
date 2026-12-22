#include <fstream>
#include <stdexcept>

int main(int argc, char** argv) {
  if (argc != 3) return 64;
  std::ifstream input(argv[1]);
  int a = 0, b = 0;
  if (!(input >> a >> b)) return 65;
  std::ofstream output(argv[2]);
  output << "#define DARWIN_GENERATED_SUM " << a + b << "\n";
  output.close();
  return output ? 0 : 66;
}
