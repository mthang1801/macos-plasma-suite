.pragma library

var MIN_YEAR = 1900;
var MAX_YEAR = 2100;

var DR = Math.PI / 180.0;
var SYNODIC_MONTH = 29.530588861;
var NM_EPOCH_JDE = 2451550.09766;

var MAX_DAY_CACHE = 256;
var MAX_NM_CACHE = 128;
var MAX_M11_CACHE = 32;
var MAX_LEAP_CACHE = 32;

var _dayCache = new Map();
var _nmCache = new Map();
var _m11Cache = new Map();
var _leapCache = new Map();

function cacheSet(map, key, value, maxSize) {
    if (map.has(key)) {
        map.delete(key);
    } else if (map.size >= maxSize) {
        map.delete(map.keys().next().value);
    }
    map.set(key, value);
    return value;
}

function isInteger(x) {
    return typeof x === "number" && isFinite(x) && Math.floor(x) === x;
}

function isLeapGregorianYear(year) {
    return (year % 4 === 0 && year % 100 !== 0) || (year % 400 === 0);
}

function daysInGregorianMonth(year, month) {
    if (month === 2) {
        return isLeapGregorianYear(year) ? 29 : 28;
    }
    if (month === 4 || month === 6 || month === 9 || month === 11) {
        return 30;
    }
    return 31;
}

function isValidGregorianDate(year, month, day) {
    if (!isInteger(year) || !isInteger(month) || !isInteger(day)) {
        return false;
    }
    if (year < MIN_YEAR || year > MAX_YEAR || month < 1 || month > 12) {
        return false;
    }
    return day >= 1 && day <= daysInGregorianMonth(year, month);
}

function jdFromDate(dd, mm, yy) {
    var a = Math.floor((14 - mm) / 12);
    var y = yy + 4800 - a;
    var m = mm + 12 * a - 3;
    return dd
        + Math.floor((153 * m + 2) / 5)
        + 365 * y
        + Math.floor(y / 4)
        - Math.floor(y / 100)
        + Math.floor(y / 400)
        - 32045;
}

// NASA Espenak & Meeus piecewise polynomial approximation for ΔT = TT - UT (seconds).
function deltaTSeconds(y) {
    var t;
    var u;
    if (y < 1920) {
        t = y - 1900;
        return -2.79 + 1.494119 * t - 0.0598939 * t * t + 0.0061966 * t * t * t - 0.000197 * t * t * t * t;
    }
    if (y < 1941) {
        t = y - 1920;
        return 21.20 + 0.84493 * t - 0.076100 * t * t + 0.0020936 * t * t * t;
    }
    if (y < 1961) {
        t = y - 1950;
        return 29.07 + 0.407 * t - (t * t) / 233.0 + (t * t * t) / 2547.0;
    }
    if (y < 1986) {
        t = y - 1975;
        return 45.45 + 1.067 * t - (t * t) / 260.0 - (t * t * t) / 718.0;
    }
    if (y < 2005) {
        t = y - 2000;
        return 63.86
            + 0.3345 * t
            - 0.060374 * t * t
            + 0.0017275 * t * t * t
            + 0.000651814 * t * t * t * t
            + 0.00002373599 * t * t * t * t * t;
    }
    if (y < 2050) {
        t = y - 2000;
        return 62.92 + 0.32217 * t + 0.005589 * t * t;
    }
    u = (y - 1820) / 100.0;
    return -20.0 + 32.0 * u * u - 0.5628 * (2150.0 - y);
}

// Jean Meeus, Astronomical Algorithms (2nd ed.), Chapter 49 — New Moon (UT).
function newMoonUT(k) {
    var T = k / 1236.85;
    var T2 = T * T;
    var T3 = T2 * T;
    var T4 = T3 * T;

    var jde = NM_EPOCH_JDE
        + SYNODIC_MONTH * k
        + 0.00015437 * T2
        - 0.000000150 * T3
        + 0.00000000073 * T4;

    var E = 1.0 - 0.002516 * T - 0.0000074 * T2;
    var E2 = E * E;

    var M = (2.5534 + 29.10535670 * k - 0.0000014 * T2 - 0.00000011 * T3) * DR;
    var Mp = (201.5643 + 385.81693528 * k + 0.0107582 * T2 + 0.00001238 * T3 - 0.000000058 * T4) * DR;
    var F = (160.7108 + 390.67050284 * k - 0.0016118 * T2 - 0.00000227 * T3 + 0.000000011 * T4) * DR;
    var omega = (124.7746 - 1.56375588 * k + 0.0020672 * T2 + 0.00000215 * T3) * DR;

    jde += -0.40720 * Math.sin(Mp)
        + 0.17241 * E * Math.sin(M)
        + 0.01608 * Math.sin(2 * Mp)
        + 0.01039 * Math.sin(2 * F)
        + 0.00739 * E * Math.sin(Mp - M)
        - 0.00514 * E * Math.sin(Mp + M)
        + 0.00208 * E2 * Math.sin(2 * M)
        - 0.00111 * Math.sin(Mp - 2 * F)
        - 0.00057 * Math.sin(Mp + 2 * F)
        + 0.00056 * E * Math.sin(2 * Mp + M)
        - 0.00042 * Math.sin(3 * Mp)
        + 0.00042 * E * Math.sin(M + 2 * F)
        + 0.00038 * E * Math.sin(M - 2 * F)
        - 0.00024 * E * Math.sin(2 * Mp - M)
        - 0.00017 * Math.sin(omega)
        - 0.00007 * Math.sin(Mp + 2 * M)
        + 0.00004 * Math.sin(2 * Mp - 2 * F)
        + 0.00004 * Math.sin(3 * M)
        + 0.00003 * Math.sin(Mp + M - 2 * F)
        + 0.00003 * Math.sin(2 * Mp + 2 * F)
        - 0.00003 * Math.sin(Mp + M + 2 * F)
        + 0.00003 * Math.sin(Mp - M + 2 * F)
        - 0.00002 * Math.sin(Mp - M - 2 * F)
        - 0.00002 * Math.sin(3 * Mp + M)
        + 0.00002 * Math.sin(4 * Mp);

    var A1 = (299.77 + 0.107408 * k - 0.009173 * T2) * DR;
    var A2 = (251.88 + 0.016321 * k) * DR;
    var A3 = (251.83 + 26.651886 * k) * DR;
    var A4 = (349.42 + 36.412478 * k) * DR;
    var A5 = (84.66 + 18.206239 * k) * DR;
    var A6 = (141.74 + 53.303771 * k) * DR;
    var A7 = (207.14 + 2.453732 * k) * DR;
    var A8 = (154.84 + 7.306860 * k) * DR;
    var A9 = (34.52 + 27.261239 * k) * DR;
    var A10 = (207.19 + 0.121824 * k) * DR;
    var A11 = (291.34 + 1.844379 * k) * DR;
    var A12 = (161.72 + 24.198154 * k) * DR;
    var A13 = (239.56 + 25.513099 * k) * DR;
    var A14 = (331.55 + 3.592518 * k) * DR;

    jde += 0.000325 * Math.sin(A1)
        + 0.000165 * Math.sin(A2)
        + 0.000164 * Math.sin(A3)
        + 0.000126 * Math.sin(A4)
        + 0.000110 * Math.sin(A5)
        + 0.000062 * Math.sin(A6)
        + 0.000060 * Math.sin(A7)
        + 0.000056 * Math.sin(A8)
        + 0.000047 * Math.sin(A9)
        + 0.000042 * Math.sin(A10)
        + 0.000040 * Math.sin(A11)
        + 0.000037 * Math.sin(A12)
        + 0.000035 * Math.sin(A13)
        + 0.000023 * Math.sin(A14);

    var approxYear = 2000.0 + (jde - 2451545.0) / 365.25;
    return jde - deltaTSeconds(approxYear) / 86400.0;
}

// Civil Julian Day Number (UTC+7) on which New Moon k occurs.
function newMoonDay(k) {
    if (_nmCache.has(k)) {
        return _nmCache.get(k);
    }
    var day = Math.floor(newMoonUT(k) + 0.5 + 7.0 / 24.0);
    return cacheSet(_nmCache, k, day, MAX_NM_CACHE);
}

// Jean Meeus, Astronomical Algorithms (2nd ed.), Chapter 25 — Apparent solar longitude [0, 360).
function apparentSunLongitudeDeg(jdUt) {
    var approxY = 2000.0 + (jdUt - 2451545.0) / 365.25;
    var jde = jdUt + deltaTSeconds(approxY) / 86400.0;
    var T = (jde - 2451545.0) / 36525.0;
    var T2 = T * T;

    var L0 = 280.46646 + 36000.76983 * T + 0.0003032 * T2;
    var M = (357.52911 + 35999.05029 * T - 0.0001537 * T2) * DR;
    var C = (1.914602 - 0.004817 * T - 0.000014 * T2) * Math.sin(M)
        + (0.019993 - 0.000101 * T) * Math.sin(2 * M)
        + 0.000289 * Math.sin(3 * M);
    var sunTrue = L0 + C;
    var omega = (125.04 - 1934.136 * T) * DR;
    var lam = sunTrue - 0.00569 - 0.00478 * Math.sin(omega);

    lam = lam - 360.0 * Math.floor(lam / 360.0);
    if (lam >= 360.0 || lam < 0.0) {
        lam = 0.0;
    }
    return lam;
}

// Solar longitude 30-degree sector (0..11) at 00:00 UTC+7 on civil JDN.
function sunLongSector(jdn) {
    return Math.floor(apparentSunLongitudeDeg(jdn - 0.5 - 7.0 / 24.0) / 30.0);
}

function lunarMonth11(yy) {
    if (_m11Cache.has(yy)) {
        return _m11Cache.get(yy);
    }
    var dec31 = jdFromDate(31, 12, yy);
    var k = Math.floor((dec31 - NM_EPOCH_JDE) / SYNODIC_MONTH);
    while (newMoonDay(k + 1) <= dec31) {
        k += 1;
    }
    while (newMoonDay(k) > dec31) {
        k -= 1;
    }
    var start = newMoonDay(k);
    if (sunLongSector(start) >= 9) {
        k -= 1;
        start = newMoonDay(k);
    }
    return cacheSet(_m11Cache, yy, { k: k, start: start }, MAX_M11_CACHE);
}

function getLeapMonthDiff(a11k) {
    if (_leapCache.has(a11k)) {
        return _leapCache.get(a11k);
    }
    var prevSector = sunLongSector(newMoonDay(a11k + 1));
    var leapDiff = 0;
    for (var i = 1; i <= 12; ++i) {
        var nextSector = sunLongSector(newMoonDay(a11k + i + 1));
        if (prevSector === nextSector) {
            leapDiff = i;
            break;
        }
        prevSector = nextSector;
    }
    return cacheSet(_leapCache, a11k, leapDiff, MAX_LEAP_CACHE);
}

function solarToLunar(year, month, day) {
    if (!isValidGregorianDate(year, month, day)) {
        return null;
    }
    var cacheKey = year * 10000 + month * 100 + day;
    if (_dayCache.has(cacheKey)) {
        return _dayCache.get(cacheKey);
    }

    var dayNumber = jdFromDate(day, month, year);
    var k = Math.floor((dayNumber - NM_EPOCH_JDE) / SYNODIC_MONTH);
    while (newMoonDay(k + 1) <= dayNumber) {
        k += 1;
    }
    while (newMoonDay(k) > dayNumber) {
        k -= 1;
    }
    var monthStart = newMoonDay(k);

    var m11This = lunarMonth11(year);
    var y11;
    var a;
    var b;
    if (monthStart < m11This.start) {
        y11 = year - 1;
        a = lunarMonth11(year - 1);
        b = m11This;
    } else {
        y11 = year;
        a = m11This;
        b = lunarMonth11(year + 1);
    }

    var diff = k - a.k;
    var lunarLeap = false;
    var rawMonth = diff + 11;

    if (b.k - a.k === 13) {
        var leapDiff = getLeapMonthDiff(a.k);
        if (leapDiff > 0 && diff >= leapDiff) {
            rawMonth = diff + 10;
            lunarLeap = (diff === leapDiff);
        }
    }

    var lunarMonth;
    var lunarYear;
    if (rawMonth > 12) {
        lunarMonth = rawMonth - 12;
        lunarYear = y11 + 1;
    } else {
        lunarMonth = rawMonth;
        lunarYear = y11;
    }

    var result = Object.freeze({
        day: dayNumber - monthStart + 1,
        month: lunarMonth,
        year: lunarYear,
        leap: lunarLeap
    });
    return cacheSet(_dayCache, cacheKey, result, MAX_DAY_CACHE);
}

function formatShort(lunar) {
    if (!lunar) {
        return "";
    }
    var base = (lunar.day === 1) ? ("1/" + lunar.month) : String(lunar.day);
    return lunar.leap ? (base + "N") : base;
}

function formatDate(lunar) {
    if (!lunar) {
        return "";
    }
    return lunar.day + "/" + lunar.month + "/" + lunar.year;
}
