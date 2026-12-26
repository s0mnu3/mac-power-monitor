// mac_power_daemon.m
// Lightweight native macOS power, sleep-energy & per-app energy collector for Apple Silicon (M1-M4).
// Zero sudo required:
//   - Active power: AppleSMC (PSTR/PDTR/PHPC/temps) + IOReport (GPU Energy) + IOKit PowerTelemetryData
//   - Sleep energy: Hardware PMU micro-watt-hour accumulators (AccumulatedSystemEnergyConsumed /
//                   AccumulatedWallEnergyEstimate) paired with CLOCK_UPTIME_RAW vs wall clock
//   - Per-app energy: Kernel rusage_info_v6 hardware energy counters (ri_energy_nj + ri_billed_energy)

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <sqlite3.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_running = 1;
static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

// ============================================================================
// AppleSMC Reader
// ============================================================================

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimitData;
    struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

static uint32_t smc_str2key(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8)  |
           ((uint32_t)(uint8_t)s[3]);
}

typedef struct {
    io_connect_t conn;
    BOOL ok;
} SMCClient;

static SMCClient smc_open(void) {
    SMCClient c = {0, NO};
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return c;
    if (IOServiceOpen(svc, mach_task_self(), 0, &c.conn) == kIOReturnSuccess) {
        c.ok = YES;
    }
    IOObjectRelease(svc);
    return c;
}

static void smc_close(SMCClient *c) {
    if (c->ok && c->conn) {
        IOServiceClose(c->conn);
        c->conn = 0;
        c->ok = NO;
    }
}

static BOOL smc_read_value(SMCClient *c, const char *keyStr, double *outVal) {
    if (!c->ok) return NO;
    SMCKeyData_t in = {0}, out = {0};
    size_t outSize = sizeof(SMCKeyData_t);
    in.key = smc_str2key(keyStr);
    in.data8 = 9;
    if (IOConnectCallStructMethod(c->conn, 2, &in, sizeof(in), &out, &outSize) != kIOReturnSuccess || out.result != 0) {
        return NO;
    }
    uint32_t dataSize = out.keyInfo.dataSize;
    uint32_t dataType = out.keyInfo.dataType;

    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = smc_str2key(keyStr);
    in.keyInfo.dataSize = dataSize;
    in.data8 = 5;
    outSize = sizeof(SMCKeyData_t);
    if (IOConnectCallStructMethod(c->conn, 2, &in, sizeof(in), &out, &outSize) != kIOReturnSuccess || out.result != 0) {
        return NO;
    }

    char t[5] = {
        (char)((dataType >> 24) & 0xff),
        (char)((dataType >> 16) & 0xff),
        (char)((dataType >> 8) & 0xff),
        (char)(dataType & 0xff),
        0
    };
    if (strcmp(t, "flt ") == 0 && dataSize == 4) {
        float f = 0;
        memcpy(&f, out.bytes, 4);
        if (isfinite(f)) {
            *outVal = (double)f;
            return YES;
        }
    } else if (strcmp(t, "sp78") == 0 && dataSize == 2) {
        int16_t raw = (int16_t)((out.bytes[0] << 8) | out.bytes[1]);
        *outVal = (double)raw / 256.0;
        return YES;
    }
    return NO;
}

static double smc_read_first(SMCClient *c, const char **keys, double minVal, double maxVal) {
    for (int i = 0; keys[i] != NULL; i++) {
        double v = 0;
        if (smc_read_value(c, keys[i], &v) && v >= minVal && v <= maxVal) {
            return v;
        }
    }
    return -1.0;
}

// ============================================================================
// IOReport Reader (GPU Energy)
// ============================================================================

typedef struct IOReportSubscriptionRef* IOReportSubscriptionRef;
typedef CFDictionaryRef (*IOReportCopyChannelsInGroup_t)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
typedef IOReportSubscriptionRef (*IOReportCreateSubscription_t)(void*, CFMutableDictionaryRef, CFMutableDictionaryRef*, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*IOReportCreateSamples_t)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
typedef CFDictionaryRef (*IOReportCreateSamplesDelta_t)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef void (*IOReportIterate_t)(CFDictionaryRef, int (^)(CFDictionaryRef));
typedef CFStringRef (*IOReportChannelGetChannelName_t)(CFDictionaryRef);
typedef CFStringRef (*IOReportChannelGetUnitLabel_t)(CFDictionaryRef);
typedef int64_t (*IOReportSimpleGetIntegerValue_t)(CFDictionaryRef, int32_t);

typedef struct {
    void *handle;
    IOReportCreateSamples_t createSamples;
    IOReportCreateSamplesDelta_t createDelta;
    IOReportIterate_t iterate;
    IOReportChannelGetChannelName_t getName;
    IOReportChannelGetUnitLabel_t getUnit;
    IOReportSimpleGetIntegerValue_t getInt;
    IOReportSubscriptionRef sub;
    CFMutableDictionaryRef subbed;
    CFDictionaryRef prevSample;
    BOOL ok;
} IOReportClient;

static IOReportClient ioreport_open(void) {
    IOReportClient r = {0};
    r.handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
    if (!r.handle) return r;
    IOReportCopyChannelsInGroup_t copyGroup = dlsym(r.handle, "IOReportCopyChannelsInGroup");
    IOReportCreateSubscription_t createSub = dlsym(r.handle, "IOReportCreateSubscription");
    r.createSamples = dlsym(r.handle, "IOReportCreateSamples");
    r.createDelta = dlsym(r.handle, "IOReportCreateSamplesDelta");
    r.iterate = dlsym(r.handle, "IOReportIterate");
    r.getName = dlsym(r.handle, "IOReportChannelGetChannelName");
    r.getUnit = dlsym(r.handle, "IOReportChannelGetUnitLabel");
    r.getInt = dlsym(r.handle, "IOReportSimpleGetIntegerValue");
    if (!copyGroup || !createSub || !r.createSamples || !r.createDelta || !r.iterate || !r.getName || !r.getUnit || !r.getInt) {
        return r;
    }
    CFDictionaryRef ch = copyGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!ch) return r;
    CFMutableDictionaryRef mch = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch);
    CFRelease(ch);
    r.sub = createSub(NULL, mch, &r.subbed, 0, NULL);
    CFRelease(mch);
    if (r.sub && r.subbed) {
        r.prevSample = r.createSamples(r.sub, r.subbed, NULL);
        r.ok = (r.prevSample != NULL);
    }
    return r;
}

typedef struct {
    double gpu_w;
    double cpu_w;
    double ane_w;
    double dram_w;
} IOReportPower;

static double energy_to_joules(int64_t val, NSString *unit) {
    if (val <= 0) return 0.0;
    if ([unit isEqualToString:@"nJ"]) return (double)val * 1e-9;
    if ([unit isEqualToString:@"uJ"]) return (double)val * 1e-6;
    if ([unit isEqualToString:@"mJ"]) return (double)val * 1e-3;
    if ([unit isEqualToString:@"J"])  return (double)val;
    return (double)val * 1e-3;
}

static IOReportPower ioreport_sample(IOReportClient *r, double dtSec) {
    IOReportPower p = {0, 0, 0, 0};
    if (!r->ok || dtSec <= 0.05) return p;
    CFDictionaryRef cur = r->createSamples(r->sub, r->subbed, NULL);
    if (!cur) return p;
    CFDictionaryRef delta = r->createDelta(r->prevSample, cur, NULL);
    CFRelease(r->prevSample);
    r->prevSample = cur;
    if (!delta) return p;

    __block double gpuJ = 0, cpuJ = 0, aneJ = 0, dramJ = 0;
    r->iterate(delta, ^int(CFDictionaryRef item) {
        CFStringRef nameRef = r->getName(item);
        CFStringRef unitRef = r->getUnit(item);
        if (!nameRef) return 0;
        int64_t val = r->getInt(item, 0);
        if (val <= 0) return 0;
        NSString *name = (__bridge NSString *)nameRef;
        NSString *unit = unitRef ? (__bridge NSString *)unitRef : @"mJ";
        double j = energy_to_joules(val, unit);
        if ([name isEqualToString:@"GPU Energy"] || [name isEqualToString:@"GPU"]) {
            gpuJ += j;
        } else if ([name isEqualToString:@"CPU Energy"]) {
            cpuJ += j;
        } else if ([name isEqualToString:@"ANE"] || [name isEqualToString:@"ANE0"]) {
            aneJ += j;
        } else if ([name isEqualToString:@"DRAM"] || [name isEqualToString:@"DRAM0"]) {
            dramJ += j;
        }
        return 0;
    });
    CFRelease(delta);
    p.gpu_w = gpuJ / dtSec;
    p.cpu_w = cpuJ / dtSec;
    p.ane_w = aneJ / dtSec;
    p.dram_w = dramJ / dtSec;
    return p;
}

// ============================================================================
// IOKit AppleSmartBattery Telemetry Reader (Hardware uWh accumulators!)
// ============================================================================

typedef struct {
    BOOL has_battery;
    int battery_pct;
    BOOL is_charging;
    BOOL external_connected;
    double telemetry_system_load_w;
    double telemetry_wall_w;
    double voltage_v;
    double current_a;
    // Calibrated on Apple Silicon: 1 unit = 1 micro-watt-hour (uWh = 1e-6 Wh)
    int64_t accum_sys_uwh;
    int64_t accum_wall_uwh;
    BOOL has_accum;
} TelemetryInfo;

static TelemetryInfo read_battery_telemetry(void) {
    TelemetryInfo info = {0};
    info.telemetry_system_load_w = -1.0;
    info.telemetry_wall_w = -1.0;

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!svc) return info;

    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess && props) {
        NSDictionary *d = (__bridge NSDictionary *)props;
        NSNumber *maxCap = d[@"MaxCapacity"];
        NSNumber *curCap = d[@"CurrentCapacity"];
        if (maxCap && [maxCap intValue] > 0) {
            info.has_battery = YES;
            info.battery_pct = curCap ? [curCap intValue] : 0;
        }
        info.is_charging = [d[@"IsCharging"] boolValue];
        info.external_connected = [d[@"ExternalConnected"] boolValue];

        NSDictionary *ptd = d[@"PowerTelemetryData"];
        if ([ptd isKindOfClass:[NSDictionary class]]) {
            NSNumber *sysLoad = ptd[@"SystemLoad"];
            if (sysLoad && [sysLoad doubleValue] > 0) {
                info.telemetry_system_load_w = [sysLoad doubleValue] / 1000.0;
            }
            NSNumber *sysV = ptd[@"SystemVoltageIn"];
            NSNumber *sysI = ptd[@"SystemCurrentIn"];
            if (sysV) info.voltage_v = [sysV doubleValue] / 1000.0;
            if (sysI) info.current_a = [sysI doubleValue] / 1000.0;

            NSNumber *sysE = ptd[@"SystemEnergyConsumed"];
            NSNumber *wallE = ptd[@"WallEnergyEstimate"];
            if (sysE && wallE && [sysE doubleValue] > 0 && info.telemetry_system_load_w > 0) {
                double ratio = [wallE doubleValue] / [sysE doubleValue];
                if (ratio >= 1.0 && ratio <= 1.6) {
                    info.telemetry_wall_w = info.telemetry_system_load_w * ratio;
                }
            }

            NSNumber *accSys = ptd[@"AccumulatedSystemEnergyConsumed"];
            NSNumber *accWall = ptd[@"AccumulatedWallEnergyEstimate"];
            if (accSys && [accSys longLongValue] > 0) {
                info.accum_sys_uwh = [accSys longLongValue];
                info.accum_wall_uwh = accWall ? [accWall longLongValue] : 0;
                info.has_accum = YES;
            }
        }
        CFRelease(props);
    }
    IOObjectRelease(svc);
    return info;
}

static int64_t read_boot_time_sec(void) {
    struct timeval tv = {0};
    size_t len = sizeof(tv);
    if (sysctlbyname("kern.boottime", &tv, &len, NULL, 0) == 0) {
        return (int64_t)tv.tv_sec;
    }
    return 0;
}

static double now_uptime_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_UPTIME_RAW, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

// ============================================================================
// Per-Process / Per-App Hardware Energy Collector (rusage_info_v6)
// ============================================================================

@interface ProcBaseline : NSObject
@property (nonatomic, assign) uint64_t startAbstime;
@property (nonatomic, assign) uint64_t energyNj;
@property (nonatomic, assign) uint64_t billedEnergyNj;
@property (nonatomic, assign) uint64_t cpuTicks;
@property (nonatomic, assign) uint64_t wakeups;
@end

@implementation ProcBaseline
@end

@interface AppDelta : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *bundlePath;
@property (nonatomic, assign) double selfEnergyJ;
@property (nonatomic, assign) double billedEnergyJ;
@property (nonatomic, assign) double cpuSec;
@property (nonatomic, assign) uint64_t wakeups;
@property (nonatomic, assign) double memBytes;
@property (nonatomic, assign) int procCount;
@end

@implementation AppDelta
@end

static NSString *resolve_app_name(const char *path, const char *comm, NSString **bundlePathOut) {
    if (path && path[0] != '\0') {
        NSString *nsPath = [NSString stringWithUTF8String:path];
        if (nsPath) {
            NSRange appRange = [nsPath rangeOfString:@".app/"];
            if (appRange.location == NSNotFound && [nsPath hasSuffix:@".app"]) {
                appRange = NSMakeRange(nsPath.length - 4, 4);
            }
            if (appRange.location != NSNotFound) {
                NSString *bundlePrefix = [nsPath substringToIndex:appRange.location + 4];
                if (bundlePathOut) *bundlePathOut = bundlePrefix;
                NSString *appBase = [[bundlePrefix lastPathComponent] stringByDeletingPathExtension];
                if (appBase.length > 0) return appBase;
            }
            NSString *base = [nsPath lastPathComponent];
            if (base.length > 0) {
                if (bundlePathOut) *bundlePathOut = nsPath;
                return base;
            }
        }
    }
    if (comm && comm[0] != '\0') {
        NSString *s = [NSString stringWithUTF8String:comm];
        if (s.length > 0) return s;
    }
    return @"Unknown";
}

// ============================================================================
// SQLite Helpers & Schema Migration
// ============================================================================

static int exec_sql_quiet(sqlite3 *db, const char *sql, BOOL quiet) {
    char *err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
    if (rc != SQLITE_OK && !quiet) {
        fprintf(stderr, "SQLite error (%d): %s\nSQL: %s\n", rc, err ? err : "", sql);
    }
    if (err) sqlite3_free(err);
    return rc;
}

static int exec_sql(sqlite3 *db, const char *sql) {
    return exec_sql_quiet(db, sql, NO);
}

static sqlite3 *open_database(const char *dbPath) {
    NSString *nsPath = [NSString stringWithUTF8String:dbPath];
    NSString *dir = [nsPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    sqlite3 *db = NULL;
    if (sqlite3_open(dbPath, &db) != SQLITE_OK) {
        fprintf(stderr, "Failed to open DB at %s: %s\n", dbPath, sqlite3_errmsg(db));
        return NULL;
    }
    sqlite3_busy_timeout(db, 5000);
    exec_sql(db, "PRAGMA journal_mode=WAL;");
    exec_sql(db, "PRAGMA synchronous=NORMAL;");
    exec_sql(db, "PRAGMA temp_store=MEMORY;");

    const char *schema =
        "CREATE TABLE IF NOT EXISTS samples ("
        "  ts INTEGER PRIMARY KEY,"
        "  dt_sec REAL NOT NULL,"
        "  system_w REAL NOT NULL,"
        "  dc_in_w REAL NOT NULL,"
        "  wall_est_w REAL NOT NULL,"
        "  soc_w REAL NOT NULL,"
        "  gpu_w REAL NOT NULL,"
        "  cpu_temp_c REAL NOT NULL,"
        "  energy_wh REAL NOT NULL,"
        "  wall_energy_wh REAL NOT NULL,"
        "  battery_pct INTEGER DEFAULT -1,"
        "  is_charging INTEGER DEFAULT 0,"
        "  external_connected INTEGER DEFAULT 1"
        ");"
        "CREATE TABLE IF NOT EXISTS hourly_stats ("
        "  hour_ts INTEGER PRIMARY KEY,"
        "  energy_wh REAL NOT NULL DEFAULT 0,"
        "  wall_energy_wh REAL NOT NULL DEFAULT 0,"
        "  active_sec REAL NOT NULL DEFAULT 0,"
        "  peak_w REAL NOT NULL DEFAULT 0,"
        "  min_w REAL NOT NULL DEFAULT 9999,"
        "  gpu_wh REAL NOT NULL DEFAULT 0,"
        "  max_temp_c REAL NOT NULL DEFAULT 0,"
        "  sample_count INTEGER NOT NULL DEFAULT 0,"
        "  sleep_energy_wh REAL NOT NULL DEFAULT 0,"
        "  sleep_wall_energy_wh REAL NOT NULL DEFAULT 0,"
        "  sleep_sec REAL NOT NULL DEFAULT 0"
        ");"
        "CREATE TABLE IF NOT EXISTS sleep_sessions ("
        "  start_ts INTEGER PRIMARY KEY,"
        "  end_ts INTEGER NOT NULL,"
        "  duration_sec REAL NOT NULL,"
        "  energy_wh REAL NOT NULL,"
        "  wall_energy_wh REAL NOT NULL,"
        "  avg_w REAL NOT NULL,"
        "  wall_avg_w REAL NOT NULL,"
        "  source TEXT NOT NULL DEFAULT 'hardware_pmu'"
        ");"
        "CREATE TABLE IF NOT EXISTS app_hourly_stats ("
        "  hour_ts INTEGER NOT NULL,"
        "  app_name TEXT NOT NULL,"
        "  bundle_path TEXT DEFAULT '',"
        "  energy_wh REAL NOT NULL DEFAULT 0,"
        "  self_energy_wh REAL NOT NULL DEFAULT 0,"
        "  billed_energy_wh REAL NOT NULL DEFAULT 0,"
        "  est_system_wh REAL NOT NULL DEFAULT 0,"
        "  cpu_sec REAL NOT NULL DEFAULT 0,"
        "  wakeups INTEGER NOT NULL DEFAULT 0,"
        "  active_sec REAL NOT NULL DEFAULT 0,"
        "  PRIMARY KEY (hour_ts, app_name)"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_app_hourly_name ON app_hourly_stats(app_name, hour_ts);"
        "CREATE TABLE IF NOT EXISTS app_realtime ("
        "  app_name TEXT PRIMARY KEY,"
        "  bundle_path TEXT DEFAULT '',"
        "  ts INTEGER NOT NULL,"
        "  power_w REAL NOT NULL,"
        "  self_w REAL NOT NULL,"
        "  billed_w REAL NOT NULL,"
        "  est_system_w REAL NOT NULL,"
        "  cpu_pct REAL NOT NULL,"
        "  wakeups_per_sec REAL NOT NULL,"
        "  mem_mb REAL NOT NULL,"
        "  proc_count INTEGER NOT NULL"
        ");"
        "CREATE TABLE IF NOT EXISTS meta ("
        "  key TEXT PRIMARY KEY,"
        "  value TEXT NOT NULL"
        ");";
    exec_sql(db, schema);

    // Safe additive migrations for existing DBs
    exec_sql_quiet(db, "ALTER TABLE hourly_stats ADD COLUMN sleep_energy_wh REAL NOT NULL DEFAULT 0;", YES);
    exec_sql_quiet(db, "ALTER TABLE hourly_stats ADD COLUMN sleep_wall_energy_wh REAL NOT NULL DEFAULT 0;", YES);
    exec_sql_quiet(db, "ALTER TABLE hourly_stats ADD COLUMN sleep_sec REAL NOT NULL DEFAULT 0;", YES);

    return db;
}

static int64_t local_hour_floor(time_t t) {
    return (int64_t)(t - (t % 3600));
}

// Distribute a sleep session cleanly across hourly_stats buckets so daily/hourly charts stay accurate
static void record_sleep_session(
    sqlite3 *db,
    sqlite3_stmt *insSleep,
    sqlite3_stmt *upsHourlySleep,
    int64_t startTs,
    int64_t endTs,
    double sleepSec,
    double sleepWh,
    double sleepWallWh
) {
    if (sleepSec < 15.0 || endTs <= startTs) return;
    if (sleepWh < 0) sleepWh = 0;
    if (sleepWallWh < sleepWh) sleepWallWh = sleepWh;

    double avgW = (sleepWh * 3600.0) / sleepSec;
    double wallAvgW = (sleepWallWh * 3600.0) / sleepSec;

    // Sanity clamp: Apple Silicon sleep power shouldn't exceed 25W average; guard against PMU wrap
    if (avgW > 25.0) {
        return;
    }

    sqlite3_reset(insSleep);
    sqlite3_bind_int64(insSleep, 1, startTs);
    sqlite3_bind_int64(insSleep, 2, endTs);
    sqlite3_bind_double(insSleep, 3, sleepSec);
    sqlite3_bind_double(insSleep, 4, sleepWh);
    sqlite3_bind_double(insSleep, 5, sleepWallWh);
    sqlite3_bind_double(insSleep, 6, avgW);
    sqlite3_bind_double(insSleep, 7, wallAvgW);
    sqlite3_bind_text(insSleep, 8, "hardware_pmu", -1, SQLITE_STATIC);
    sqlite3_step(insSleep);

    double totalWallSpan = (double)(endTs - startTs);
    if (totalWallSpan <= 0) totalWallSpan = sleepSec;

    int64_t cursor = startTs;
    while (cursor < endTs) {
        int64_t hStart = local_hour_floor((time_t)cursor);
        int64_t hEnd = hStart + 3600;
        int64_t segEnd = (endTs < hEnd) ? endTs : hEnd;
        double frac = (double)(segEnd - cursor) / totalWallSpan;
        if (frac > 0) {
            sqlite3_reset(upsHourlySleep);
            sqlite3_bind_int64(upsHourlySleep, 1, hStart);
            sqlite3_bind_double(upsHourlySleep, 2, sleepWh * frac);
            sqlite3_bind_double(upsHourlySleep, 3, sleepWallWh * frac);
            sqlite3_bind_double(upsHourlySleep, 4, sleepSec * frac);
            sqlite3_step(upsHourlySleep);
        }
        cursor = segEnd;
    }
    (void)db;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        signal(SIGINT, handle_signal);
        signal(SIGTERM, handle_signal);

        NSString *defaultDb = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MacPowerStats/power.db"];
        const char *envDb = getenv("MAC_POWER_DB");
        NSString *dbPathStr = envDb ? [NSString stringWithUTF8String:envDb] : defaultDb;
        int intervalSec = 5;
        BOOL onceMode = NO;

        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--db") == 0 && i + 1 < argc) {
                dbPathStr = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--interval") == 0 && i + 1 < argc) {
                intervalSec = atoi(argv[++i]);
                if (intervalSec < 2) intervalSec = 2;
                if (intervalSec > 60) intervalSec = 60;
            } else if (strcmp(argv[i], "--once") == 0) {
                onceMode = YES;
            }
        }

        sqlite3 *db = open_database([dbPathStr UTF8String]);
        if (!db) return 1;

        // Store machine metadata
        char modelBuf[128] = {0};
        size_t modelLen = sizeof(modelBuf);
        sysctlbyname("hw.model", modelBuf, &modelLen, NULL, 0);
        char cpuBuf[128] = {0};
        size_t cpuLen = sizeof(cpuBuf);
        sysctlbyname("machdep.cpu.brand_string", cpuBuf, &cpuLen, NULL, 0);
        int64_t bootTimeSec = read_boot_time_sec();

        sqlite3_stmt *metaStmt = NULL;
        sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?);", -1, &metaStmt, NULL);
        if (metaStmt) {
            sqlite3_bind_text(metaStmt, 1, "hw_model", -1, SQLITE_STATIC);
            sqlite3_bind_text(metaStmt, 2, modelBuf, -1, SQLITE_TRANSIENT);
            sqlite3_step(metaStmt); sqlite3_reset(metaStmt);
            sqlite3_bind_text(metaStmt, 1, "cpu_brand", -1, SQLITE_STATIC);
            sqlite3_bind_text(metaStmt, 2, cpuBuf, -1, SQLITE_TRANSIENT);
            sqlite3_step(metaStmt); sqlite3_reset(metaStmt);
            sqlite3_bind_text(metaStmt, 1, "interval_sec", -1, SQLITE_STATIC);
            NSString *intStr = [NSString stringWithFormat:@"%d", intervalSec];
            sqlite3_bind_text(metaStmt, 2, [intStr UTF8String], -1, SQLITE_TRANSIENT);
            sqlite3_step(metaStmt); sqlite3_reset(metaStmt);
            sqlite3_bind_text(metaStmt, 1, "boot_time_sec", -1, SQLITE_STATIC);
            NSString *btStr = [NSString stringWithFormat:@"%lld", bootTimeSec];
            sqlite3_bind_text(metaStmt, 2, [btStr UTF8String], -1, SQLITE_TRANSIENT);
            sqlite3_step(metaStmt);
            sqlite3_finalize(metaStmt);
        }

        SMCClient smc = smc_open();
        IOReportClient ior = ioreport_open();
        mach_timebase_info_data_t tb = {1, 1};
        mach_timebase_info(&tb);
        double ticksToSec = ((double)tb.numer / (double)tb.denom) * 1e-9;

        NSMutableDictionary<NSNumber *, ProcBaseline *> *baselines = [NSMutableDictionary dictionary];
        uint64_t prevSampleAbsTime = mach_absolute_time();
        double prevUptime = now_uptime_sec();
        time_t prevEpoch = time(NULL);
        TelemetryInfo initTel = read_battery_telemetry();
        int64_t prevAccumSysUwh = initTel.has_accum ? initTel.accum_sys_uwh : -1;
        int64_t prevAccumWallUwh = initTel.has_accum ? initTel.accum_wall_uwh : -1;
        time_t lastPruneTs = 0;
        BOOL hasBaseline = NO;

        // Prepare reusable SQL statements
        sqlite3_stmt *insSample = NULL;
        sqlite3_stmt *upsHourly = NULL;
        sqlite3_stmt *upsHourlySleep = NULL;
        sqlite3_stmt *insSleep = NULL;
        sqlite3_stmt *upsAppHourly = NULL;
        sqlite3_stmt *delAppRt = NULL;
        sqlite3_stmt *insAppRt = NULL;
        sqlite3_stmt *updMeta = NULL;

        sqlite3_prepare_v2(db,
            "INSERT OR REPLACE INTO samples "
            "(ts, dt_sec, system_w, dc_in_w, wall_est_w, soc_w, gpu_w, cpu_temp_c, energy_wh, wall_energy_wh, battery_pct, is_charging, external_connected) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);", -1, &insSample, NULL);

        sqlite3_prepare_v2(db,
            "INSERT INTO hourly_stats (hour_ts, energy_wh, wall_energy_wh, active_sec, peak_w, min_w, gpu_wh, max_temp_c, sample_count) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1) "
            "ON CONFLICT(hour_ts) DO UPDATE SET "
            "  energy_wh = energy_wh + excluded.energy_wh,"
            "  wall_energy_wh = wall_energy_wh + excluded.wall_energy_wh,"
            "  active_sec = active_sec + excluded.active_sec,"
            "  peak_w = MAX(peak_w, excluded.peak_w),"
            "  min_w = MIN(min_w, excluded.min_w),"
            "  gpu_wh = gpu_wh + excluded.gpu_wh,"
            "  max_temp_c = MAX(max_temp_c, excluded.max_temp_c),"
            "  sample_count = sample_count + 1;", -1, &upsHourly, NULL);

        sqlite3_prepare_v2(db,
            "INSERT INTO hourly_stats (hour_ts, sleep_energy_wh, sleep_wall_energy_wh, sleep_sec) "
            "VALUES (?, ?, ?, ?) "
            "ON CONFLICT(hour_ts) DO UPDATE SET "
            "  sleep_energy_wh = sleep_energy_wh + excluded.sleep_energy_wh,"
            "  sleep_wall_energy_wh = sleep_wall_energy_wh + excluded.sleep_wall_energy_wh,"
            "  sleep_sec = sleep_sec + excluded.sleep_sec;", -1, &upsHourlySleep, NULL);

        sqlite3_prepare_v2(db,
            "INSERT OR REPLACE INTO sleep_sessions "
            "(start_ts, end_ts, duration_sec, energy_wh, wall_energy_wh, avg_w, wall_avg_w, source) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?);", -1, &insSleep, NULL);

        sqlite3_prepare_v2(db,
            "INSERT INTO app_hourly_stats (hour_ts, app_name, bundle_path, energy_wh, self_energy_wh, billed_energy_wh, est_system_wh, cpu_sec, wakeups, active_sec) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
            "ON CONFLICT(hour_ts, app_name) DO UPDATE SET "
            "  bundle_path = CASE WHEN excluded.bundle_path != '' THEN excluded.bundle_path ELSE app_hourly_stats.bundle_path END,"
            "  energy_wh = energy_wh + excluded.energy_wh,"
            "  self_energy_wh = self_energy_wh + excluded.self_energy_wh,"
            "  billed_energy_wh = billed_energy_wh + excluded.billed_energy_wh,"
            "  est_system_wh = est_system_wh + excluded.est_system_wh,"
            "  cpu_sec = cpu_sec + excluded.cpu_sec,"
            "  wakeups = wakeups + excluded.wakeups,"
            "  active_sec = active_sec + excluded.active_sec;", -1, &upsAppHourly, NULL);

        sqlite3_prepare_v2(db, "DELETE FROM app_realtime;", -1, &delAppRt, NULL);
        sqlite3_prepare_v2(db,
            "INSERT OR REPLACE INTO app_realtime "
            "(app_name, bundle_path, ts, power_w, self_w, billed_w, est_system_w, cpu_pct, wakeups_per_sec, mem_mb, proc_count) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);", -1, &insAppRt, NULL);
        sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?);", -1, &updMeta, NULL);

        const char *pstrKeys[] = {"PSTR", NULL};
        const char *pdtrKeys[] = {"PDTR", "PD0R", NULL};
        const char *socKeys[]  = {"PHPC", "PMVC", "PPMR", NULL};
        const char *tempKeys[] = {"Tp09", "Tp01", "Tp05", "Tp0D", "Tg05", "Ts0P", NULL};

        while (g_running) {
            @autoreleasepool {
                double nowUptime = now_uptime_sec();
                time_t nowEpoch = time(NULL);
                uint64_t nowAbsTime = mach_absolute_time();

                double uptimeDt = nowUptime - prevUptime;
                double wallDt = (double)(nowEpoch - prevEpoch);
                double sleepSec = wallDt - uptimeDt;

                // Read per-process rusage_info_v6
                int pidCap = proc_listallpids(NULL, 0);
                if (pidCap < 256) pidCap = 256;
                pidCap = pidCap * 2;
                pid_t *pids = (pid_t *)malloc(sizeof(pid_t) * (size_t)pidCap);
                int pidCount = pids ? proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)pidCap)) : 0;

                NSMutableDictionary<NSNumber *, ProcBaseline *> *nextBaselines = [NSMutableDictionary dictionaryWithCapacity:(NSUInteger)pidCount];
                NSMutableDictionary<NSString *, AppDelta *> *appDeltas = [NSMutableDictionary dictionary];
                double totalMeasuredAppJ = 0.0;

                for (int i = 0; i < pidCount; i++) {
                    pid_t pid = pids[i];
                    if (pid <= 0) continue;
                    struct rusage_info_v6 ri;
                    memset(&ri, 0, sizeof(ri));
                    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ri) != 0) {
                        continue;
                    }
                    uint64_t cpuTicks = ri.ri_user_time + ri.ri_system_time;
                    NSNumber *pidKey = @(pid);
                    ProcBaseline *prev = baselines[pidKey];

                    ProcBaseline *cur = [[ProcBaseline alloc] init];
                    cur.startAbstime = ri.ri_proc_start_abstime;
                    cur.energyNj = ri.ri_energy_nj;
                    cur.billedEnergyNj = ri.ri_billed_energy;
                    cur.cpuTicks = cpuTicks;
                    cur.wakeups = ri.ri_pkg_idle_wkups;
                    nextBaselines[pidKey] = cur;

                    if (!hasBaseline) continue;

                    uint64_t dEnergyNj = 0;
                    uint64_t dBilledNj = 0;
                    uint64_t dCpuTicks = 0;
                    uint64_t dWakeups = 0;

                    if (prev && prev.startAbstime == ri.ri_proc_start_abstime) {
                        if (ri.ri_energy_nj >= prev.energyNj) dEnergyNj = ri.ri_energy_nj - prev.energyNj;
                        if (ri.ri_billed_energy >= prev.billedEnergyNj) dBilledNj = ri.ri_billed_energy - prev.billedEnergyNj;
                        if (cpuTicks >= prev.cpuTicks) dCpuTicks = cpuTicks - prev.cpuTicks;
                        if (ri.ri_pkg_idle_wkups >= prev.wakeups) dWakeups = ri.ri_pkg_idle_wkups - prev.wakeups;
                    } else if (ri.ri_proc_start_abstime >= prevSampleAbsTime) {
                        dEnergyNj = ri.ri_energy_nj;
                        dBilledNj = ri.ri_billed_energy;
                        dCpuTicks = cpuTicks;
                        dWakeups = ri.ri_pkg_idle_wkups;
                    } else {
                        continue;
                    }

                    char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
                    pathBuf[0] = '\0';
                    proc_pidpath(pid, pathBuf, sizeof(pathBuf));
                    char commBuf[256];
                    commBuf[0] = '\0';
                    proc_name(pid, commBuf, sizeof(commBuf));

                    NSString *bundlePath = @"";
                    NSString *appName = resolve_app_name(pathBuf, commBuf, &bundlePath);

                    AppDelta *ad = appDeltas[appName];
                    if (!ad) {
                        ad = [[AppDelta alloc] init];
                        ad.appName = appName;
                        ad.bundlePath = bundlePath;
                        appDeltas[appName] = ad;
                    } else if (ad.bundlePath.length == 0 && bundlePath.length > 0) {
                        ad.bundlePath = bundlePath;
                    }

                    double selfJ = (double)dEnergyNj * 1e-9;
                    double billedJ = (double)dBilledNj * 1e-9;
                    ad.selfEnergyJ += selfJ;
                    ad.billedEnergyJ += billedJ;
                    ad.cpuSec += (double)dCpuTicks * ticksToSec;
                    ad.wakeups += dWakeups;
                    ad.memBytes += (double)ri.ri_phys_footprint;
                    ad.procCount += 1;
                    totalMeasuredAppJ += (selfJ + billedJ);
                }
                if (pids) free(pids);

                baselines = nextBaselines;
                prevSampleAbsTime = nowAbsTime;

                TelemetryInfo tel = read_battery_telemetry();

                if (!hasBaseline) {
                    hasBaseline = YES;
                    prevUptime = nowUptime;
                    prevEpoch = nowEpoch;
                    if (tel.has_accum) {
                        prevAccumSysUwh = tel.accum_sys_uwh;
                        prevAccumWallUwh = tel.accum_wall_uwh;
                    }
                    for (int s = 0; s < (onceMode ? 2 : intervalSec) && g_running; s++) {
                        sleep(1);
                    }
                    continue;
                }

                // Determine active sample dt safely using uptime clock (immune to sleep!)
                double activeDt = uptimeDt;
                if (activeDt < 0.2) activeDt = 0.2;
                if (activeDt > (double)intervalSec * 4.0 + 15.0) activeDt = (double)intervalSec;

                // Read hardware active power sensors
                double systemW = smc_read_first(&smc, pstrKeys, 0.1, 400.0);
                double dcInW = smc_read_first(&smc, pdtrKeys, 0.1, 450.0);
                double socW = smc_read_first(&smc, socKeys, 0.0, 350.0);
                double tempC = smc_read_first(&smc, tempKeys, 10.0, 125.0);

                if (systemW < 0) {
                    if (tel.telemetry_system_load_w > 0) systemW = tel.telemetry_system_load_w;
                    else if (dcInW > 0) systemW = dcInW;
                    else systemW = 0.0;
                }
                if (dcInW < 0) dcInW = systemW;
                if (socW < 0) socW = 0.0;
                if (tempC < 0) tempC = 0.0;

                double effRatio = 1.15;
                if (tel.telemetry_system_load_w > 0 && tel.telemetry_wall_w > tel.telemetry_system_load_w) {
                    effRatio = tel.telemetry_wall_w / tel.telemetry_system_load_w;
                }
                double wallEstW = (dcInW > systemW ? dcInW : systemW) * effRatio;

                IOReportPower iorP = ioreport_sample(&ior, activeDt);
                double gpuW = iorP.gpu_w;
                if (gpuW < 0 || gpuW > systemW + 50.0) gpuW = 0.0;

                double energyWh = systemW * (activeDt / 3600.0);
                double wallEnergyWh = wallEstW * (activeDt / 3600.0);
                double gpuWh = gpuW * (activeDt / 3600.0);
                int64_t hourTs = local_hour_floor(nowEpoch);

                // Check if system slept since previous sample (sleepSec >= 15s)
                BOOL detectedSleep = (sleepSec >= 15.0 && wallDt >= 20.0 && tel.has_accum && prevAccumSysUwh >= 0);
                double sleepSysWh = 0.0;
                double sleepWallWh = 0.0;
                if (detectedSleep) {
                    if (tel.accum_sys_uwh >= prevAccumSysUwh) {
                        double totalDeltaSysWh = (double)(tel.accum_sys_uwh - prevAccumSysUwh) * 1e-6;
                        double totalDeltaWallWh = (tel.accum_wall_uwh >= prevAccumWallUwh && prevAccumWallUwh >= 0)
                            ? (double)(tel.accum_wall_uwh - prevAccumWallUwh) * 1e-6
                            : totalDeltaSysWh * effRatio;
                        // Subtract active edge window energy so sleep energy isn't inflated by wake spike
                        sleepSysWh = totalDeltaSysWh - energyWh;
                        if (sleepSysWh < 0.0) sleepSysWh = 0.0;
                        sleepWallWh = totalDeltaWallWh - wallEnergyWh;
                        if (sleepWallWh < sleepSysWh) sleepWallWh = sleepSysWh * effRatio;
                    } else {
                        detectedSleep = NO;
                    }
                }

                // Write transaction
                exec_sql(db, "BEGIN IMMEDIATE;");

                if (detectedSleep) {
                    int64_t sleepStartTs = (int64_t)prevEpoch + (int64_t)(activeDt * 0.5);
                    int64_t sleepEndTs = (int64_t)nowEpoch - (int64_t)(activeDt * 0.5);
                    if (sleepEndTs <= sleepStartTs) {
                        sleepStartTs = (int64_t)prevEpoch;
                        sleepEndTs = (int64_t)nowEpoch;
                    }
                    record_sleep_session(db, insSleep, upsHourlySleep, sleepStartTs, sleepEndTs, sleepSec, sleepSysWh, sleepWallWh);
                }

                sqlite3_reset(insSample);
                sqlite3_bind_int64(insSample, 1, (int64_t)nowEpoch);
                sqlite3_bind_double(insSample, 2, activeDt);
                sqlite3_bind_double(insSample, 3, systemW);
                sqlite3_bind_double(insSample, 4, dcInW);
                sqlite3_bind_double(insSample, 5, wallEstW);
                sqlite3_bind_double(insSample, 6, socW);
                sqlite3_bind_double(insSample, 7, gpuW);
                sqlite3_bind_double(insSample, 8, tempC);
                sqlite3_bind_double(insSample, 9, energyWh);
                sqlite3_bind_double(insSample, 10, wallEnergyWh);
                sqlite3_bind_int(insSample, 11, tel.has_battery ? tel.battery_pct : -1);
                sqlite3_bind_int(insSample, 12, tel.is_charging ? 1 : 0);
                sqlite3_bind_int(insSample, 13, tel.external_connected ? 1 : 0);
                sqlite3_step(insSample);

                sqlite3_reset(upsHourly);
                sqlite3_bind_int64(upsHourly, 1, hourTs);
                sqlite3_bind_double(upsHourly, 2, energyWh);
                sqlite3_bind_double(upsHourly, 3, wallEnergyWh);
                sqlite3_bind_double(upsHourly, 4, activeDt);
                sqlite3_bind_double(upsHourly, 5, systemW);
                sqlite3_bind_double(upsHourly, 6, systemW);
                sqlite3_bind_double(upsHourly, 7, gpuWh);
                sqlite3_bind_double(upsHourly, 8, tempC);
                sqlite3_step(upsHourly);

                // Replace realtime app snapshot
                sqlite3_reset(delAppRt);
                sqlite3_step(delAppRt);

                for (NSString *appName in appDeltas) {
                    AppDelta *ad = appDeltas[appName];
                    double totalJ = ad.selfEnergyJ + ad.billedEnergyJ;
                    double totalAppWh = totalJ / 3600.0;
                    double selfWh = ad.selfEnergyJ / 3600.0;
                    double billedWh = ad.billedEnergyJ / 3600.0;
                    double share = (totalMeasuredAppJ > 1e-6) ? (totalJ / totalMeasuredAppJ) : 0.0;
                    double estSysWh = energyWh * share;

                    double powerW = totalJ / activeDt;
                    double selfW = ad.selfEnergyJ / activeDt;
                    double billedW = ad.billedEnergyJ / activeDt;
                    double estSysW = systemW * share;
                    double cpuPct = (ad.cpuSec / activeDt) * 100.0;
                    double wkupsSec = (double)ad.wakeups / activeDt;
                    double memMb = ad.memBytes / (1024.0 * 1024.0);

                    if (totalJ > 1e-4 || ad.cpuSec > 0.001) {
                        sqlite3_reset(upsAppHourly);
                        sqlite3_bind_int64(upsAppHourly, 1, hourTs);
                        sqlite3_bind_text(upsAppHourly, 2, [appName UTF8String], -1, SQLITE_TRANSIENT);
                        sqlite3_bind_text(upsAppHourly, 3, [ad.bundlePath UTF8String], -1, SQLITE_TRANSIENT);
                        sqlite3_bind_double(upsAppHourly, 4, totalAppWh);
                        sqlite3_bind_double(upsAppHourly, 5, selfWh);
                        sqlite3_bind_double(upsAppHourly, 6, billedWh);
                        sqlite3_bind_double(upsAppHourly, 7, estSysWh);
                        sqlite3_bind_double(upsAppHourly, 8, ad.cpuSec);
                        sqlite3_bind_int64(upsAppHourly, 9, (int64_t)ad.wakeups);
                        sqlite3_bind_double(upsAppHourly, 10, activeDt);
                        sqlite3_step(upsAppHourly);
                    }

                    if (powerW >= 0.001 || cpuPct >= 0.1 || memMb >= 20.0) {
                        sqlite3_reset(insAppRt);
                        sqlite3_bind_text(insAppRt, 1, [appName UTF8String], -1, SQLITE_TRANSIENT);
                        sqlite3_bind_text(insAppRt, 2, [ad.bundlePath UTF8String], -1, SQLITE_TRANSIENT);
                        sqlite3_bind_int64(insAppRt, 3, (int64_t)nowEpoch);
                        sqlite3_bind_double(insAppRt, 4, powerW);
                        sqlite3_bind_double(insAppRt, 5, selfW);
                        sqlite3_bind_double(insAppRt, 6, billedW);
                        sqlite3_bind_double(insAppRt, 7, estSysW);
                        sqlite3_bind_double(insAppRt, 8, cpuPct);
                        sqlite3_bind_double(insAppRt, 9, wkupsSec);
                        sqlite3_bind_double(insAppRt, 10, memMb);
                        sqlite3_bind_int(insAppRt, 11, ad.procCount);
                        sqlite3_step(insAppRt);
                    }
                }

                // Heartbeat meta
                sqlite3_reset(updMeta);
                sqlite3_bind_text(updMeta, 1, "last_sample_ts", -1, SQLITE_STATIC);
                NSString *tsStr = [NSString stringWithFormat:@"%ld", (long)nowEpoch];
                sqlite3_bind_text(updMeta, 2, [tsStr UTF8String], -1, SQLITE_TRANSIENT);
                sqlite3_step(updMeta);

                exec_sql(db, "COMMIT;");

                prevUptime = nowUptime;
                prevEpoch = nowEpoch;
                if (tel.has_accum) {
                    prevAccumSysUwh = tel.accum_sys_uwh;
                    prevAccumWallUwh = tel.accum_wall_uwh;
                }

                if (nowEpoch - lastPruneTs > 3600) {
                    lastPruneTs = nowEpoch;
                    NSString *pruneSql = [NSString stringWithFormat:@"DELETE FROM samples WHERE ts < %ld;", (long)(nowEpoch - 14 * 86400)];
                    exec_sql(db, [pruneSql UTF8String]);
                }

                if (onceMode) break;

                for (int s = 0; s < intervalSec && g_running; s++) {
                    sleep(1);
                }
            }
        }

        sqlite3_finalize(insSample);
        sqlite3_finalize(upsHourly);
        sqlite3_finalize(upsHourlySleep);
        sqlite3_finalize(insSleep);
        sqlite3_finalize(upsAppHourly);
        sqlite3_finalize(delAppRt);
        sqlite3_finalize(insAppRt);
        sqlite3_finalize(updMeta);
        sqlite3_close(db);
        smc_close(&smc);
    }
    return 0;
}
