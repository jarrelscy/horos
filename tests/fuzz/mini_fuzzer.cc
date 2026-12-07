#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <signal.h>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <vector>

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *Data, size_t Size);

struct CovRange {
  uint8_t *start;
  uint8_t *stop;
};

static std::vector<CovRange> &GetCovRanges() {
  static std::vector<CovRange> ranges;
  return ranges;
}

extern "C" void __sanitizer_cov_8bit_counters_init(uint8_t *start, uint8_t *stop) {
  if (start && stop && stop > start) {
    GetCovRanges().push_back({start, stop});
  }
}
extern "C" void __sanitizer_cov_pcs_init(const uintptr_t *, const uintptr_t *) {}
extern "C" void __sanitizer_cov_trace_cmp1(uint8_t, uint8_t) {}
extern "C" void __sanitizer_cov_trace_cmp2(uint16_t, uint16_t) {}
extern "C" void __sanitizer_cov_trace_cmp4(uint32_t, uint32_t) {}
extern "C" void __sanitizer_cov_trace_cmp8(uint64_t, uint64_t) {}
extern "C" void __sanitizer_cov_trace_const_cmp1(uint8_t, uint8_t) {}
extern "C" void __sanitizer_cov_trace_const_cmp2(uint16_t, uint16_t) {}
extern "C" void __sanitizer_cov_trace_const_cmp4(uint32_t, uint32_t) {}
extern "C" void __sanitizer_cov_trace_const_cmp8(uint64_t, uint64_t) {}
extern "C" void __sanitizer_cov_trace_switch(uint64_t, uint64_t *) {}
extern "C" void __sanitizer_cov_trace_div4(uint32_t) {}
extern "C" void __sanitizer_cov_trace_div8(uint64_t) {}
extern "C" void __sanitizer_cov_trace_gep(uintptr_t) {}

static uint64_t Fnv1a(const uint8_t *data, size_t len) {
  uint64_t h = 14695981039346656037ULL;
  for (size_t i = 0; i < len; ++i) {
    h ^= data[i];
    h *= 1099511628211ULL;
  }
  return h;
}

struct Rng {
  uint64_t s;
  explicit Rng(uint64_t seed) : s(seed ? seed : 0x9e3779b97f4a7c15ULL) {}
  uint64_t Next() {
    uint64_t x = s;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    s = x;
    return x;
  }
  size_t Rand(size_t n) { return n ? (Next() % n) : 0; }
};

static bool ReadFile(const std::string &path, std::vector<uint8_t> &out, size_t max_len) {
  FILE *f = fopen(path.c_str(), "rb");
  if (!f) return false;
  fseek(f, 0, SEEK_END);
  long sz = ftell(f);
  if (sz < 0) { fclose(f); return false; }
  fseek(f, 0, SEEK_SET);
  size_t to_read = std::min((size_t)sz, max_len);
  out.resize(to_read);
  if (to_read > 0 && fread(out.data(), 1, to_read, f) != to_read) {
    fclose(f);
    return false;
  }
  fclose(f);
  return true;
}

static bool WriteFile(const std::string &path, const uint8_t *data, size_t len) {
  FILE *f = fopen(path.c_str(), "wb");
  if (!f) return false;
  if (len > 0) fwrite(data, 1, len, f);
  fclose(f);
  return true;
}

static void LoadCorpus(const std::string &dir, std::vector<std::vector<uint8_t>> &corpus, size_t max_len) {
  DIR *d = opendir(dir.c_str());
  if (!d) return;
  struct dirent *ent;
  while ((ent = readdir(d)) != nullptr) {
    if (ent->d_name[0] == '.') continue;
    std::string p = dir + "/" + ent->d_name;
    struct stat st;
    if (stat(p.c_str(), &st) == 0 && S_ISREG(st.st_mode)) {
      std::vector<uint8_t> buf;
      if (ReadFile(p, buf, max_len)) {
        corpus.push_back(std::move(buf));
      }
    }
  }
  closedir(d);
}

static void Mutate(std::vector<uint8_t> &buf, const std::vector<std::vector<uint8_t>> &corpus,
                   Rng &rng, size_t max_len) {
  static const int8_t interesting8[] = {-128, -1, 0, 1, 16, 32, 64, 100, 127};
  static const int16_t interesting16[] = {-32768, -129, 128, 255, 256, 512, 1000, 1024, 4096, 32767, -1};
  static const int32_t interesting32[] = {-2147483648, -100663046, -32769, 32768, 65535, 65536, 100663045, 2147483647, -1, 0};

  int num_mutations = 1 + (int)rng.Rand(6);
  for (int m = 0; m < num_mutations; ++m) {
    if (buf.empty()) {
      size_t n = 1 + rng.Rand(64);
      buf.resize(n);
      for (size_t i = 0; i < n; ++i) buf[i] = (uint8_t)rng.Next();
      continue;
    }
    int op = (int)rng.Rand(12);
    switch (op) {
      case 0: {
        size_t pos = rng.Rand(buf.size());
        buf[pos] ^= (uint8_t)(1U << rng.Rand(8));
        break;
      }
      case 1: {
        size_t pos = rng.Rand(buf.size());
        buf[pos] = (uint8_t)rng.Next();
        break;
      }
      case 2: {
        size_t pos = rng.Rand(buf.size());
        int delta = (int)rng.Rand(70) - 35;
        buf[pos] = (uint8_t)((int)buf[pos] + delta);
        break;
      }
      case 3: {
        size_t pos = rng.Rand(buf.size());
        buf[pos] = (uint8_t)interesting8[rng.Rand(sizeof(interesting8))];
        break;
      }
      case 4: {
        if (buf.size() >= 2) {
          size_t pos = rng.Rand(buf.size() - 1);
          uint16_t v = (uint16_t)interesting16[rng.Rand(sizeof(interesting16) / 2)];
          if (rng.Rand(2)) v = __builtin_bswap16(v);
          memcpy(&buf[pos], &v, 2);
        }
        break;
      }
      case 5: {
        if (buf.size() >= 4) {
          size_t pos = rng.Rand(buf.size() - 3);
          uint32_t v = (uint32_t)interesting32[rng.Rand(sizeof(interesting32) / 4)];
          if (rng.Rand(2)) v = __builtin_bswap32(v);
          memcpy(&buf[pos], &v, 4);
        }
        break;
      }
      case 6: {
        if (buf.size() > 1) {
          size_t len = 1 + rng.Rand(std::min((size_t)64, buf.size() - 1));
          size_t pos = rng.Rand(buf.size() - len + 1);
          buf.erase(buf.begin() + pos, buf.begin() + pos + len);
        }
        break;
      }
      case 7: {
        if (buf.size() < max_len) {
          size_t len = 1 + rng.Rand(std::min((size_t)32, max_len - buf.size()));
          size_t pos = rng.Rand(buf.size() + 1);
          std::vector<uint8_t> ins(len);
          uint8_t fill = (uint8_t)rng.Next();
          bool repeat = rng.Rand(2);
          for (size_t i = 0; i < len; ++i) ins[i] = repeat ? fill : (uint8_t)rng.Next();
          buf.insert(buf.begin() + pos, ins.begin(), ins.end());
        }
        break;
      }
      case 8: {
        if (buf.size() > 4) {
          size_t len = 1 + rng.Rand(std::min((size_t)64, buf.size() / 2));
          size_t src = rng.Rand(buf.size() - len + 1);
          size_t dst = rng.Rand(buf.size() - len + 1);
          memmove(&buf[dst], &buf[src], len);
        }
        break;
      }
      case 9: {
        if (!corpus.empty()) {
          const auto &other = corpus[rng.Rand(corpus.size())];
          if (!other.empty()) {
            size_t split1 = rng.Rand(buf.size());
            size_t split2 = rng.Rand(other.size());
            size_t tail = std::min(other.size() - split2, max_len - split1);
            buf.resize(split1 + tail);
            if (tail > 0) memcpy(&buf[split1], &other[split2], tail);
          }
        }
        break;
      }
      case 10: {
        if (buf.size() > 4) {
          buf.resize(1 + rng.Rand(buf.size() - 1));
        }
        break;
      }
      case 11: {
        if (buf.size() >= 4) {
          size_t pos = rng.Rand(buf.size() - 3);
          uint8_t v = rng.Rand(2) ? 0xFF : 0x00;
          memset(&buf[pos], v, 4);
        }
        break;
      }
    }
  }
  if (buf.size() > max_len) buf.resize(max_len);
}

struct SharedSlot {
  volatile uint64_t execs;
  volatile uint64_t cov_edges;
  volatile uint64_t cur_size;
  uint8_t cur_data[256 * 1024];
};

static size_t TotalCovSize() {
  size_t total = 0;
  for (const auto &r : GetCovRanges()) total += (size_t)(r.stop - r.start);
  return total;
}

static void ClearCov() {
  for (const auto &r : GetCovRanges()) {
    memset(r.start, 0, (size_t)(r.stop - r.start));
  }
}

static size_t MergeCov(std::vector<uint8_t> &global_cov, size_t &total_edges) {
  size_t new_edges = 0;
  size_t off = 0;
  for (const auto &r : GetCovRanges()) {
    size_t n = (size_t)(r.stop - r.start);
    for (size_t i = 0; i < n; ++i) {
      uint8_t v = r.start[i];
      if (v) {
        uint8_t bucket = (v >= 128) ? 128 : (v >= 32) ? 64 : (v >= 16) ? 32 : (v >= 8) ? 16 : (v >= 4) ? 8 : (v >= 2) ? 4 : 1;
        if ((global_cov[off + i] & bucket) == 0) {
          if (global_cov[off + i] == 0) total_edges++;
          global_cov[off + i] |= bucket;
          new_edges++;
        }
      }
    }
    off += n;
  }
  return new_edges;
}

static void RunWorker(const std::string &corpus_dir, SharedSlot *slot,
                      size_t max_len, int timeout_sec, uint64_t seed, int worker_id,
                      time_t end_time) {
  Rng rng(seed ^ ((uint64_t)getpid() * 0x9e3779b97f4a7c15ULL) ^ (uint64_t)worker_id);
  std::vector<std::vector<uint8_t>> corpus;
  LoadCorpus(corpus_dir, corpus, max_len);
  if (corpus.empty()) {
    corpus.push_back({0, 0, 0, 0});
  }

  size_t cov_sz = TotalCovSize();
  std::vector<uint8_t> global_cov(cov_sz, 0);
  size_t total_edges = 0;

  for (size_t i = 0; i < corpus.size(); ++i) {
    if (time(nullptr) >= end_time) _exit(0);
    const auto &inp = corpus[i];
    size_t sz = std::min(inp.size(), sizeof(slot->cur_data));
    slot->cur_size = sz;
    if (sz > 0) memcpy(slot->cur_data, inp.data(), sz);
    ClearCov();
    alarm(timeout_sec);
    LLVMFuzzerTestOneInput(inp.data(), inp.size());
    alarm(0);
    MergeCov(global_cov, total_edges);
    slot->execs++;
    slot->cov_edges = total_edges;
  }

  std::vector<uint8_t> cur;
  while (time(nullptr) < end_time) {
    cur = corpus[rng.Rand(corpus.size())];
    Mutate(cur, corpus, rng, max_len);
    size_t sz = std::min(cur.size(), sizeof(slot->cur_data));
    slot->cur_size = sz;
    if (sz > 0) memcpy(slot->cur_data, cur.data(), sz);
    ClearCov();
    alarm(timeout_sec);
    LLVMFuzzerTestOneInput(cur.data(), cur.size());
    alarm(0);
    slot->execs++;
    size_t added = MergeCov(global_cov, total_edges);
    if (added > 0) {
      slot->cov_edges = total_edges;
      if (corpus.size() < 4096) {
        corpus.push_back(cur);
        char fname[512];
        snprintf(fname, sizeof(fname), "%s/cov_%016llx", corpus_dir.c_str(), (unsigned long long)Fnv1a(cur.data(), cur.size()));
        WriteFile(fname, cur.data(), cur.size());
      }
    }
  }
  _exit(0);
}

int main(int argc, char **argv) {
  size_t max_len = 131072;
  int max_total_time = 30;
  int timeout_sec = 5;
  int jobs = 2;
  std::string artifact_prefix = "./";
  std::vector<std::string> positional;

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    if (a.rfind("-max_len=", 0) == 0) max_len = (size_t)atoll(a.c_str() + 9);
    else if (a.rfind("-max_total_time=", 0) == 0) max_total_time = atoi(a.c_str() + 16);
    else if (a.rfind("-timeout=", 0) == 0) timeout_sec = atoi(a.c_str() + 9);
    else if (a.rfind("-fork=", 0) == 0) jobs = std::max(1, atoi(a.c_str() + 6));
    else if (a.rfind("-artifact_prefix=", 0) == 0) artifact_prefix = a.substr(17);
    else if (a.rfind("-", 0) == 0) { /* ignore other libFuzzer flags */ }
    else positional.push_back(a);
  }

  if (max_len > 256 * 1024) max_len = 256 * 1024;

  // Repro mode when positional args are regular files
  if (!positional.empty()) {
    struct stat st;
    if (stat(positional[0].c_str(), &st) == 0 && S_ISREG(st.st_mode)) {
      for (const auto &p : positional) {
        std::vector<uint8_t> buf;
        if (ReadFile(p, buf, 16 * 1024 * 1024)) {
          fprintf(stderr, "Running: %s (%zu bytes)\n", p.c_str(), buf.size());
          alarm(timeout_sec);
          LLVMFuzzerTestOneInput(buf.data(), buf.size());
          alarm(0);
          fprintf(stderr, "Executed %s successfully\n", p.c_str());
        } else {
          fprintf(stderr, "Failed to read: %s\n", p.c_str());
          return 1;
        }
      }
      return 0;
    }
  }

  std::string corpus_dir = positional.empty() ? "." : positional[0];
  time_t start_time = time(nullptr);
  time_t end_time = start_time + max_total_time;

  std::vector<SharedSlot *> slots(jobs, nullptr);
  std::vector<pid_t> pids(jobs, -1);
  for (int i = 0; i < jobs; ++i) {
    slots[i] = (SharedSlot *)mmap(nullptr, sizeof(SharedSlot), PROT_READ | PROT_WRITE,
                                  MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    memset(slots[i], 0, sizeof(SharedSlot));
  }

  uint64_t total_execs = 0;
  uint64_t max_cov = 0;
  int crashes_found = 0;
  int timeouts_found = 0;
  uint64_t respawn_seq = 1;

  auto spawn_worker = [&](int idx) {
    slots[idx]->execs = 0;
    slots[idx]->cur_size = 0;
    pid_t pid = fork();
    if (pid == 0) {
      char logp[512];
      snprintf(logp, sizeof(logp), "%sworker_%d.log", artifact_prefix.c_str(), idx);
      int fd = open(logp, O_CREAT | O_WRONLY | O_TRUNC, 0644);
      if (fd >= 0) { dup2(fd, STDERR_FILENO); dup2(fd, STDOUT_FILENO); close(fd); }
      RunWorker(corpus_dir, slots[idx], max_len, timeout_sec,
                (uint64_t)time(nullptr) + respawn_seq * 1337ULL, idx, end_time);
    }
    pids[idx] = pid;
    respawn_seq++;
  };

  for (int i = 0; i < jobs; ++i) spawn_worker(i);

  while (time(nullptr) < end_time) {
    int status = 0;
    pid_t done = waitpid(-1, &status, WNOHANG);
    if (done > 0) {
      int idx = -1;
      for (int i = 0; i < jobs; ++i) if (pids[i] == done) idx = i;
      if (idx >= 0) {
        total_execs += slots[idx]->execs;
        if (slots[idx]->cov_edges > max_cov) max_cov = slots[idx]->cov_edges;
        bool crashed = false;
        bool timed_out = false;
        if (WIFSIGNALED(status)) {
          int sig = WTERMSIG(status);
          if (sig == SIGALRM) timed_out = true;
          else crashed = true;
        } else if (WIFEXITED(status) && WEXITSTATUS(status) != 0) {
          crashed = true;
        }
        if (crashed || timed_out) {
          size_t sz = std::min((size_t)slots[idx]->cur_size, sizeof(slots[idx]->cur_data));
          uint64_t h = Fnv1a(slots[idx]->cur_data, sz);
          char outp[512];
          snprintf(outp, sizeof(outp), "%s%s-%016llx", artifact_prefix.c_str(),
                   timed_out ? "timeout" : "crash", (unsigned long long)h);
          WriteFile(outp, slots[idx]->cur_data, sz);
          char logsrc[512], logdst[512];
          snprintf(logsrc, sizeof(logsrc), "%sworker_%d.log", artifact_prefix.c_str(), idx);
          snprintf(logdst, sizeof(logdst), "%s.log", outp);
          rename(logsrc, logdst);
          if (timed_out) timeouts_found++;
          else crashes_found++;
          fprintf(stderr, "[+%lds] %s saved: %s (%zu bytes) | execs=%llu cov=%llu\n",
                  (long)(time(nullptr) - start_time), timed_out ? "TIMEOUT" : "CRASH",
                  outp, sz, (unsigned long long)total_execs, (unsigned long long)max_cov);
        }
        pids[idx] = -1;
        if (time(nullptr) < end_time) spawn_worker(idx);
      }
    } else {
      usleep(50000);
    }
  }

  for (int i = 0; i < jobs; ++i) {
    if (pids[i] > 0) {
      kill(pids[i], SIGTERM);
      int st = 0;
      waitpid(pids[i], &st, 0);
      total_execs += slots[i]->execs;
      if (slots[i]->cov_edges > max_cov) max_cov = slots[i]->cov_edges;
    }
    munmap(slots[i], sizeof(SharedSlot));
  }

  fprintf(stderr, "DONE: time=%ds total_execs=%llu max_cov=%llu crashes=%d timeouts=%d\n",
          max_total_time, (unsigned long long)total_execs, (unsigned long long)max_cov,
          crashes_found, timeouts_found);
  return (crashes_found == 0 && timeouts_found == 0) ? 0 : 1;
}
