import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:night_reader/core/utils/network_utils.dart';
import 'package:night_reader/core/utils/public_suffix.dart';

import '../js_extensions_base.dart';

/// 書源直接用的 Java 類別（Rhino 讓規則 JS 直接用整個 Java）：照書源實際的
/// 用法挑，行為照 JDK 與 Android。全部收在一個閉包裡，只放出 `Packages` 與
/// Rhino 的頂層套件名稱（`android`、`javax`、`com`、`cn`、`okhttp3`）；書源
/// 的 jsLib 宣告同名的全域變數也不會蓋掉這裡互相用到的類別。`java` 被 Legado
/// 的 java 物件佔走，同 Legado 要寫 `Packages.java`。
///
/// 要在 [JsJavaObject.injectJavaObjectJs] 之後注入：用到那裡的 `java`、
/// `JavaString`、加解密類別與 `buildHttpResponse`。
extension JsJavaClasses on JsExtensionsBase {
  void injectJavaClasses() {
    runtime.onMessage(
      '_bigInteger',
      (dynamic args) => jsonEncode(_bigIntegerOp(args as List)),
    );
    runtime.onMessage(
      '_sysProps',
      (dynamic args) => jsonEncode(JavaSystemProperties.handle(args as List)),
    );
    runtime.onMessage('_topPrivateDomain', (dynamic args) {
      final host = '$args';
      return jsonEncode(
        NetworkUtils.isIPAddress(host) ? null : registrableDomain(host),
      );
    });
    runtime.evaluate(r'''
(function(global) {
  var java = global.java;
  var JavaString = global.JavaString;
  var normalizeByteArray = global.normalizeByteArray;
  var javaList = global.__lrJavaList;
  var normalizeRuleResult = global.__lrNormalizeRuleResult;
  var buildHttpResponse = global.buildHttpResponse;
  var JsDate = global.Date;
  var JsMap = global.Map;
  var JsSet = global.Set;
  var send = global.sendMessage;

  function named(name, value) {
    Object.defineProperty(value, '__lrClassName', { value: name, enumerable: false });
    return value;
  }
  function hide(target, name, fn) {
    Object.defineProperty(target, name, { value: fn, enumerable: false, configurable: true, writable: true });
  }
  function javaError(type, message) {
    var e = new Error(type + (message ? ': ' + message : ''));
    e.javaClass = type;
    return e;
  }
  function isText(v) { return typeof v === 'string' || v instanceof JavaString; }
  function bytesOf(v) { return isText(v) ? java.strToBytes(String(v), 'UTF-8') : normalizeByteArray(v); }
  /// byte[] 的 (陣列, 起點, 長度) 切片，照 Java 檢查界線。
  function slice(bytes, off, len) {
    var start = off == null ? 0 : off;
    var count = len == null ? bytes.length - start : len;
    if (start < 0 || count < 0 || start + count > bytes.length) {
      throw javaError('java.lang.IndexOutOfBoundsException');
    }
    return bytes.slice(start, start + count);
  }
  function toByte(v) { return v & 0xFF; }

  // ─── java.lang ─────────────────────────────────────────────
  var Thread = named('Thread', {
    // 停住這條書源 isolate，同 Java；畫面那條 isolate 不能停，直接丟錯誤
    // （ADR 0034）。
    sleep: function(ms) {
      if (Number(ms) < 0) throw javaError('java.lang.IllegalArgumentException', 'timeout value is negative');
      global.__lrWait('_sleep', Number(ms) || 0);
    }
  });
  var LockSupport = named('LockSupport', {
    parkNanos: function(blockerOrNanos, nanos) {
      var n = nanos === undefined ? blockerOrNanos : nanos;
      if (Number(n) > 0) global.__lrWait('_sleep', Math.floor(Number(n) / 1e6));
    }
  });
  var JavaSystem = named('System', {
    currentTimeMillis: function() { return JsDate.now(); },
    nanoTime: function() { return JsDate.now() * 1e6; },
    getProperties: function() { return getSystemProperties(); },
    getProperty: function(k, d) { return getSystemProperties().getProperty(k, d); },
    setProperty: function(k, v) { return getSystemProperties().setProperty(k, v); },
    // 先複製來源那一段：來源與目的是同一個陣列、區段重疊時同 Java。
    arraycopy: function(src, srcPos, dest, destPos, length) {
      if (srcPos < 0 || destPos < 0 || length < 0 ||
          srcPos + length > src.length || destPos + length > dest.length) {
        throw javaError('java.lang.ArrayIndexOutOfBoundsException');
      }
      var part = Array.prototype.slice.call(src, srcPos, srcPos + length);
      for (var i = 0; i < length; i++) dest[destPos + i] = part[i];
    }
  });

  function StringBuilder(init) { this._s = init == null || typeof init === 'number' ? '' : String(init); }
  StringBuilder.prototype.append = function(v, off, len) {
    if (Array.isArray(v)) v = v.slice(off || 0, len == null ? v.length : (off || 0) + len).join('');
    this._s += String(v);
    return this;
  };
  StringBuilder.prototype.insert = function(i, v) { this._s = this._s.substring(0, i) + String(v) + this._s.substring(i); return this; };
  StringBuilder.prototype.length = function() { return this._s.length; };
  StringBuilder.prototype.charAt = function(i) { return this._s.charAt(i); };
  // 照 Java：代理對（emoji 這類）整個字倒過來，不拆開。
  StringBuilder.prototype.reverse = function() { this._s = Array.from(this._s).reverse().join(''); return this; };
  StringBuilder.prototype.setLength = function(n) {
    if (n < 0) throw javaError('java.lang.StringIndexOutOfBoundsException');
    while (this._s.length < n) this._s += '\u0000';
    this._s = this._s.substring(0, n);
  };
  StringBuilder.prototype.deleteCharAt = function(i) { this._s = this._s.substring(0, i) + this._s.substring(i + 1); return this; };
  StringBuilder.prototype.indexOf = function(s) { return this._s.indexOf(String(s)); };
  StringBuilder.prototype.toString = function() { return this._s; };
  named('StringBuilder', StringBuilder);

  /// 系統屬性存在 Dart 那一側（[JavaSystemProperties]），整個書源 isolate 共用。
  function sysProps(op) {
    return JSON.parse(send('_sysProps', JSON.stringify(Array.prototype.slice.call(arguments))));
  }

  /// AtomicLong／AtomicInteger／AtomicBoolean。放進系統屬性後值改存在 Dart
  /// 的一個格子（`_cell`），之後哪一次執行拿到它，讀寫的都是同一個值，同
  /// Java 裡共用的那一個物件。
  function atomic(name, initial) {
    function Atomic(v) { this._v = v === undefined ? initial : v; }
    Atomic.prototype._read = function() { return this._cell == null ? this._v : sysProps('cellGet', this._cell); };
    Atomic.prototype._write = function(v) { if (this._cell == null) this._v = v; else sysProps('cellSet', this._cell, v); };
    Atomic.prototype.get = function() { return this._read(); };
    Atomic.prototype.set = function(v) { this._write(v); };
    Atomic.prototype.getAndSet = function(v) { var old = this._read(); this._write(v); return old; };
    Atomic.prototype.addAndGet = function(d) { var v = this._read() + d; this._write(v); return v; };
    Atomic.prototype.getAndAdd = function(d) { var old = this._read(); this._write(old + d); return old; };
    Atomic.prototype.incrementAndGet = function() { return this.addAndGet(1); };
    Atomic.prototype.decrementAndGet = function() { return this.addAndGet(-1); };
    Atomic.prototype.getAndIncrement = function() { return this.getAndAdd(1); };
    Atomic.prototype.getAndDecrement = function() { return this.getAndAdd(-1); };
    Atomic.prototype.compareAndSet = function(e, v) { if (this._read() === e) { this._write(v); return true; } return false; };
    Atomic.prototype.toString = function() { return String(this._read()); };
    return named(name, Atomic);
  }
  var atomics = {
    AtomicLong: atomic('AtomicLong', 0),
    AtomicInteger: atomic('AtomicInteger', 0),
    AtomicBoolean: atomic('AtomicBoolean', false)
  };
  function atomicName(v) {
    for (var name in atomics) if (v instanceof atomics[name]) return name;
    return null;
  }

  // ─── java.util 集合 ────────────────────────────────────────
  /// java.util.HashMap／LinkedHashMap：照放進去的順序；鍵照 Java 分型別（數字
  /// 1 和文字 "1" 是兩個鍵）。文字鍵也照屬性讀得到（map.key、map["key"]），和
  /// Legado 交給書源的 Map 一樣；交回 Dart 時是一般物件。
  function JavaMap(init) {
    hide(this, '_m', new JsMap());
    if (init != null && typeof init === 'object') this.putAll(init);
  }
  /// Java 的 String 照內容比：JavaString 當鍵時換成一般文字，和 "abc" 是同一個鍵。
  function mapKey(k) { return k instanceof JavaString ? String(k) : k; }
  /// 值一樣就一樣的代號：文字、數字、布林照值（分型別，1 和 "1" 不同），其他
  /// 物件是它自己。
  function valueId(v) {
    if (v == null) return 'null';
    if (typeof v === 'string' || v instanceof JavaString) return 's:' + String(v);
    return typeof v === 'object' || typeof v === 'function' ? v : typeof v + ':' + String(v);
  }
  global.__lrValueId = valueId;
  function npe() { return javaError('java.lang.NullPointerException'); }
  JavaMap.prototype.__lrMap = true;
  /// `_m`、`_cmp` 這類內部欄位（不列舉的自有屬性）：同名的鍵不放上屬性，免得
  /// 蓋掉 Map 自己的資料。
  function isInternal(obj, k) {
    var d = Object.getOwnPropertyDescriptor(obj, k);
    return d != null && !d.enumerable;
  }
  JavaMap.prototype._order = function() { return Array.from(this._m.keys()); };
  /// HashMap 收 null 鍵與 null 值；Hashtable（Properties）、TreeMap 覆寫成丟 NPE。
  JavaMap.prototype._checkKey = function(k) {};
  JavaMap.prototype._checkValue = function(v) {};
  /// 文字鍵也照屬性讀得到；鍵名和這個 Map 原型鏈上的方法同名時不放，免得
  /// 蓋掉方法（Properties 的 getProperty 這類子類方法也算）。
  JavaMap.prototype._mirror = function(k, v, present) {
    if (typeof k !== 'string' || k in Object.getPrototypeOf(this) || isInternal(this, k)) return;
    if (present) Object.defineProperty(this, k, { value: v, enumerable: true, configurable: true, writable: true });
    else delete this[k];
  };
  JavaMap.prototype.put = function(k, v) {
    k = mapKey(k);
    this._checkKey(k);
    this._checkValue(v);
    var old = this._m.has(k) ? this._m.get(k) : null;
    this._m.set(k, v);
    this._mirror(k, v, true);
    return old;
  };
  JavaMap.prototype.get = function(k) {
    k = mapKey(k);
    this._checkKey(k);
    return this._m.has(k) ? this._m.get(k) : null;
  };
  JavaMap.prototype.getOrDefault = function(k, d) {
    k = mapKey(k);
    this._checkKey(k);
    return this._m.has(k) ? this._m.get(k) : d;
  };
  JavaMap.prototype.containsKey = function(k) {
    k = mapKey(k);
    this._checkKey(k);
    return this._m.has(k);
  };
  JavaMap.prototype.containsValue = function(v) {
    this._checkValue(v);
    var values = Array.from(this._m.values());
    for (var i = 0; i < values.length; i++) if (global.__lrJavaEquals(values[i], v)) return true;
    return false;
  };
  /// remove(key)：交回原本的值；remove(key, value)：值相等（equals）才移除，交回有沒有移除。
  JavaMap.prototype.remove = function(k, v) {
    if (arguments.length >= 2) {
      this._checkValue(v);
      if (!this.containsKey(k) || !global.__lrJavaEquals(this.get(k), v)) return false;
      this.remove(k);
      return true;
    }
    k = mapKey(k);
    this._checkKey(k);
    if (!this._m.has(k)) return null;
    var old = this._m.get(k);
    this._m.delete(k);
    this._mirror(k, null, false);
    return old;
  };
  JavaMap.prototype.size = function() { return this._m.size; };
  JavaMap.prototype.isEmpty = function() { return this._m.size === 0; };
  JavaMap.prototype.clear = function() {
    var self = this;
    this._order().forEach(function(k) { self._mirror(k, null, false); });
    this._m.clear();
  };
  JavaMap.prototype.keySet = function() { return javaList(this._order()); };
  JavaMap.prototype.values = function() { var m = this._m; return javaList(this._order().map(function(k) { return m.get(k); })); };
  JavaMap.prototype.entrySet = function() {
    var m = this._m;
    return javaList(this._order().map(function(k) {
      return { key: k, value: m.get(k), getKey: function() { return k; }, getValue: function() { return m.get(k); } };
    }));
  };
  JavaMap.prototype.putAll = function(map) {
    var self = this;
    if (map && map.__lrMap) map._order().forEach(function(k) { self.put(k, map._m.get(k)); });
    else Object.keys(map).forEach(function(k) { self.put(k, map[k]); });
  };
  JavaMap.prototype.forEach = function(fn) { var m = this._m; this._order().forEach(function(k) { fn(k, m.get(k)); }); };
  // Java 8 加進 Map 的方法，行為照 HashMap：函式是 null、merge 的值是 null 時
  // 先丟 NullPointerException；算出 null 就移除那個鍵。函式照 Rhino 把 JS 函式
  // 當 Java 的 Function、BiFunction：直接是函式，或有 apply 方法的物件；交回
  // undefined 當 null。
  function callJavaFunction(f, args) {
    var v = typeof f === 'function' ? f.apply(null, args) : f.apply.apply(f, args);
    return v === undefined ? null : v;
  }
  JavaMap.prototype.putIfAbsent = function(k, v) {
    this._checkValue(v);
    var cur = this.get(k);
    if (cur == null) this.put(k, v);
    return cur;
  };
  JavaMap.prototype.computeIfAbsent = function(k, f) {
    if (f == null) throw npe();
    var cur = this.get(k);
    if (cur != null) return cur;
    var v = callJavaFunction(f, [k]);
    if (v != null) this.put(k, v);
    return v;
  };
  JavaMap.prototype.computeIfPresent = function(k, f) {
    if (f == null) throw npe();
    var cur = this.get(k);
    if (cur == null) return null;
    var v = callJavaFunction(f, [k, cur]);
    if (v == null) this.remove(k); else this.put(k, v);
    return v;
  };
  JavaMap.prototype.compute = function(k, f) {
    if (f == null) throw npe();
    var v = callJavaFunction(f, [k, this.get(k)]);
    if (v == null) { this.remove(k); return null; }
    this.put(k, v);
    return v;
  };
  JavaMap.prototype.merge = function(k, value, f) {
    if (value == null || f == null) throw npe();
    var cur = this.get(k);
    var v = cur == null ? value : callJavaFunction(f, [cur, value]);
    if (v == null) this.remove(k); else this.put(k, v);
    return v;
  };
  /// replace(key, value)：有這個鍵才換，交回原本的值；replace(key, old, new)：
  /// 現在的值和 old 相等（equals）才換，交回有沒有換。
  JavaMap.prototype.replace = function(k, a, b) {
    if (arguments.length >= 3) {
      this._checkValue(a);
      this._checkValue(b);
      if (!this.containsKey(k) || !global.__lrJavaEquals(this.get(k), a)) return false;
      this.put(k, b);
      return true;
    }
    this._checkValue(a);
    return this.containsKey(k) ? this.put(k, a) : null;
  };
  JavaMap.prototype.toJSON = function() {
    var o = {}, m = this._m;
    this._order().forEach(function(k) { o[String(k)] = m.get(k); });
    return o;
  };
  JavaMap.prototype.toString = function() {
    var m = this._m;
    return '{' + this._order().map(function(k) { return k + '=' + m.get(k); }).join(', ') + '}';
  };
  function HashMap(init) { JavaMap.call(this, init); }
  HashMap.prototype = Object.create(JavaMap.prototype);
  HashMap.prototype.constructor = HashMap;
  named('HashMap', HashMap);
  function LinkedHashMap(init) { JavaMap.call(this, init); }
  LinkedHashMap.prototype = Object.create(JavaMap.prototype);
  named('LinkedHashMap', LinkedHashMap);
  /// java.util.Properties（Hashtable）：鍵和值都不能是 null（丟 NPE）；
  /// getProperty 只交出文字值，找不到時交出預設值或 null。
  function Properties() { JavaMap.call(this); }
  Properties.prototype = Object.create(JavaMap.prototype);
  Properties.prototype.constructor = Properties;
  Properties.prototype._checkKey = function(k) { if (k == null) throw npe(); };
  Properties.prototype._checkValue = function(v) { if (v == null) throw npe(); };
  Properties.prototype.getProperty = function(k, d) {
    var v = this.get(k);
    return isText(v) ? v : (d === undefined ? null : d);
  };
  Properties.prototype.setProperty = function(k, v) { return this.put(k, v); };
  /// 鍵和值都是文字的那幾項。
  Properties.prototype.stringPropertyNames = function() {
    var m = this._m;
    return javaList(this._order().filter(function(k) { return isText(k) && isText(m.get(k)); }));
  };
  named('Properties', Properties);

  /// System.getProperties()：Legado 是整個 App 共用 JVM 的那一份，書源拿來在
  /// 每次執行之間存東西（例如搜尋限流的下一次時間）。夜讀每次解析開一個新的
  /// JS 引擎，所以資料放在 Dart 那一側（[JavaSystemProperties]），整個書源
  /// isolate 共用；這個引擎拿到的 Properties 讀寫都直接落在那裡。
  ///
  /// 值：文字、數字、true/false 照原樣；AtomicLong／AtomicInteger／AtomicBoolean
  /// 存成 Dart 的一個格子，每次拿到的都讀寫同一個值；其他物件在同一個引擎裡
  /// 拿回同一個物件，別的引擎拿到的是內容相同的一份複製。
  var localObjects = new JsMap();
  var localAtomics = new JsMap();
  function encodeSysValue(v) {
    if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean') return v;
    if (v instanceof JavaString) return String(v);
    var name = atomicName(v);
    if (name != null) {
      if (v._cell == null) hide(v, '_cell', sysProps('cellNew', v._v));
      localAtomics.set(v._cell, v);
      return { __atomic: v._cell, type: name };
    }
    var stamp = sysProps('stamp');
    localObjects.set(stamp, v);
    return { __object: normalizeRuleResult(v), stamp: stamp };
  }
  function decodeSysValue(v) {
    if (v == null || typeof v !== 'object') return v;
    if (v.__atomic != null) {
      if (localAtomics.has(v.__atomic)) return localAtomics.get(v.__atomic);
      var a = Object.create(atomics[v.type].prototype);
      hide(a, '_cell', v.__atomic);
      localAtomics.set(v.__atomic, a);
      return a;
    }
    if (localObjects.has(v.stamp)) return localObjects.get(v.stamp);
    return v.__object;
  }
  /// 給 JavaMap 當 `_m` 用的 Map，讀寫都送到 Dart。鍵照 JSON 送，數字 1 與
  /// 文字 "1" 照舊是兩個鍵。
  function SysPropsStore() {}
  SysPropsStore.prototype.has = function(k) { return sysProps('has', k); };
  SysPropsStore.prototype.get = function(k) { return decodeSysValue(sysProps('get', k)); };
  SysPropsStore.prototype.set = function(k, v) { sysProps('put', k, encodeSysValue(v)); return this; };
  SysPropsStore.prototype.delete = function(k) { return sysProps('remove', k); };
  SysPropsStore.prototype.keys = function() { return sysProps('keys'); };
  SysPropsStore.prototype.values = function() {
    var self = this;
    return this.keys().map(function(k) { return self.get(k); });
  };
  SysPropsStore.prototype.clear = function() { sysProps('clear'); };
  Object.defineProperty(SysPropsStore.prototype, 'size', { get: function() { return sysProps('size'); } });

  function SystemProperties() {
    hide(this, '_m', new SysPropsStore());
  }
  SystemProperties.prototype = Object.create(Properties.prototype);
  SystemProperties.prototype.constructor = Properties;
  /// 屬性寫法讀到的是 Dart 那邊現在的值（別的引擎改過也是）。
  SystemProperties.prototype._mirror = function(k, v, present) {
    if (typeof k !== 'string' || k in Object.getPrototypeOf(this) || isInternal(this, k)) return;
    var self = this;
    if (present) {
      Object.defineProperty(this, k, {
        get: function() { return self.get(k); },
        set: function(x) { self.put(k, x); },
        enumerable: true, configurable: true
      });
    } else {
      delete this[k];
    }
  };
  /// 把屬性寫法對齊 Dart 那邊現在有的鍵（別的引擎可能加了或刪了）。
  SystemProperties.prototype._sync = function() {
    var self = this, keys = this._order(), present = new JsMap();
    keys.forEach(function(k) { present.set(k, true); self._mirror(k, null, true); });
    Object.keys(this).forEach(function(k) { if (!present.has(k)) delete self[k]; });
    return this;
  };
  named('Properties', SystemProperties);
  var systemProperties = null;
  function getSystemProperties() {
    if (systemProperties == null) systemProperties = new SystemProperties();
    return systemProperties._sync();
  }
  /// java.util.TreeMap：鍵照自然順序（數字照大小、文字照 Java 的 compareTo），
  /// 或照給的 comparator。
  function TreeMap(arg) {
    var comparator = typeof arg === 'function' ? arg : (arg && typeof arg.compare === 'function' ? function(a, b) { return arg.compare(a, b); } : null);
    hide(this, '_cmp', comparator);
    JavaMap.call(this, typeof arg === 'object' && !comparator ? arg : null);
  }
  TreeMap.prototype = Object.create(JavaMap.prototype);
  TreeMap.prototype._order = function() {
    var cmp = this._cmp || function(a, b) { return a < b ? -1 : (a > b ? 1 : 0); };
    return Array.from(this._m.keys()).sort(cmp);
  };
  /// 照自然順序排的 TreeMap 不收 null 鍵（Java 丟 NPE）。
  TreeMap.prototype._checkKey = function(k) { if (k == null && !this._cmp) throw npe(); };
  TreeMap.prototype.firstKey = function() { return this._order()[0]; };
  TreeMap.prototype.lastKey = function() { var o = this._order(); return o[o.length - 1]; };
  named('TreeMap', TreeMap);
  /// Legado 交給書源的 Map（登入資料、Cookie、網址參數這類），從一般物件做成。
  function wrapMap(obj) {
    if (obj == null) return null;
    var map = new LinkedHashMap();
    Object.keys(obj).forEach(function(k) { map.put(k, obj[k]); });
    return map;
  }

  /// java.math.BigInteger（書源簽章的 64 位元雜湊、Diffie-Hellman 的 modPow）。這個
  /// QuickJS 沒有 BigInt：值存成十進位字串，運算交給 Dart 的 BigInt（`_bigInteger`）。
  /// 位元組陣列照 Java 是二補數、高位在前，值和夜讀其他位元組陣列一樣是 0–255。
  function bigOp() {
    var reply = JSON.parse(send('_bigInteger', JSON.stringify(Array.prototype.slice.call(arguments))));
    if (reply.error) throw javaError(reply.error, reply.message);
    return reply.value;
  }
  function BigInteger(a, b) {
    if (!(this instanceof BigInteger)) return new BigInteger(a, b);
    var value;
    if (a && a.__lrBigDecimal != null) {
      value = a.__lrBigDecimal;
    } else if (isText(a)) {
      value = bigOp('parse', String(a), b == null ? 10 : Number(b));
    } else if (typeof a === 'number' && b != null && typeof b.nextBytes === 'function') {
      // BigInteger(numBits, rnd)：0 到 2^numBits − 1 的隨機數。
      var random = [];
      for (var r = 0; r < Math.ceil(a / 8); r++) random.push(0);
      b.nextBytes(random);
      value = bigOp('random', random.map(toByte), a);
    } else if (typeof a === 'number' && b != null) {
      // BigInteger(signum, magnitude)
      value = bigOp('magnitude', a, normalizeByteArray(b).map(toByte));
    } else {
      // BigInteger(byte[])：二補數。
      value = bigOp('bytes', normalizeByteArray(a).map(toByte));
    }
    hide(this, '_v', value);
  }
  function big(v) { return v instanceof BigInteger ? v._v : String(Math.trunc(Number(v))); }
  function wrap(decimal) { return new BigInteger({ __lrBigDecimal: decimal }); }
  function op(name) {
    return function(o, m) { return wrap(bigOp(name, this._v, o == null ? null : big(o), m == null ? null : big(m))); };
  }
  var BP = BigInteger.prototype;
  ['add', 'subtract', 'multiply', 'divide', 'remainder', 'mod', 'modPow',
   'modInverse', 'and', 'or', 'xor', 'andNot', 'min', 'max'].forEach(function(name) { BP[name] = op(name); });
  ['negate', 'abs', 'not'].forEach(function(name) {
    BP[name] = function() { return wrap(bigOp(name, this._v)); };
  });
  ['pow', 'shiftLeft', 'shiftRight', 'setBit', 'clearBit', 'flipBit'].forEach(function(name) {
    BP[name] = function(n) { return wrap(bigOp(name, this._v, Number(n))); };
  });
  BP.testBit = function(n) { return bigOp('testBit', this._v, Number(n)); };
  BP.bitLength = function() { return bigOp('bitLength', this._v); };
  BP.bitCount = function() { return bigOp('bitCount', this._v); };
  BP.signum = function() { return this._v === '0' ? 0 : (this._v.charAt(0) === '-' ? -1 : 1); };
  BP.compareTo = function(o) { return bigOp('compare', this._v, big(o)); };
  BP.equals = function(o) { return o instanceof BigInteger && o._v === this._v; };
  BP.intValue = function() { return bigOp('intValue', this._v); };
  BP.longValue = function() { return bigOp('longValue', this._v); };
  BP.doubleValue = function() { return Number(this._v); };
  BP.toString = function(radix) { return radix == null || Number(radix) === 10 ? this._v : bigOp('toString', this._v, Number(radix)); };
  BP.valueOf = function() { return Number(this._v); };
  BP.hashCode = function() { return bigOp('hashCode', this._v); };
  BP.toByteArray = function() { return bigOp('toByteArray', this._v); };
  BigInteger.valueOf = function(n) { return wrap(big(n)); };
  BigInteger.ZERO = wrap('0');
  BigInteger.ONE = wrap('1');
  BigInteger.TWO = wrap('2');
  BigInteger.TEN = wrap('10');
  named('BigInteger', BigInteger);

  /// java.util.ArrayList／LinkedList：JS 陣列加上 Java List 的方法。
  function ArrayList(init) {
    var list = [];
    if (init != null && typeof init === 'object') {
      var items = typeof init.toArray === 'function' ? init.toArray() : init;
      for (var i = 0; i < items.length; i++) list.push(items[i]);
    }
    hide(list, 'add', function(a, b) {
      if (b === undefined) { list.push(a); return true; }
      list.splice(a, 0, b);
    });
    hide(list, 'get', function(i) {
      if (i < 0 || i >= list.length) throw javaError('java.lang.IndexOutOfBoundsException', 'Index: ' + i + ', Size: ' + list.length);
      return list[i];
    });
    hide(list, 'set', function(i, v) { var old = list[i]; list[i] = v; return old; });
    hide(list, 'size', function() { return list.length; });
    hide(list, 'isEmpty', function() { return list.length === 0; });
    hide(list, 'indexOf', function(v) { return global.__lrJavaIndexOf(list, v); });
    hide(list, 'lastIndexOf', function(v) { return global.__lrJavaLastIndexOf(list, v); });
    hide(list, 'contains', function(v) { return global.__lrJavaIndexOf(list, v) >= 0; });
    hide(list, 'remove', function(v) {
      if (typeof v === 'number') return list.splice(v, 1)[0];
      var i = list.indexOf(v);
      if (i < 0) return false;
      list.splice(i, 1);
      return true;
    });
    hide(list, 'addAll', function(more) {
      var items = typeof more.toArray === 'function' ? more.toArray() : more;
      for (var j = 0; j < items.length; j++) list.push(items[j]);
      return items.length > 0;
    });
    hide(list, 'clear', function() { list.length = 0; });
    hide(list, 'toArray', function() { return list.slice(); });
    hide(list, 'iterator', function() { return global.__lrJavaIterator(list); });
    hide(list, 'subList', function(from, to) { return global.__lrSubList(list, from, to); });
    hide(list, 'toString', function() { return global.__lrJavaListText(list); });
    return list;
  }
  named('ArrayList', ArrayList);
  var LinkedList = named('LinkedList', function(init) { return new ArrayList(init); });
  /// java.util.HashSet：remove 照值刪除、傳回有沒有刪。
  function HashSet(init) {
    var set = new ArrayList();
    // 已經有的值另外記一份，幾千章的目錄去重時不必每加一筆就從頭比；清單
    // 被別的方法改過（長度對不上）就重記。
    var seen = new JsSet();
    function has(v) {
      if (seen.size !== set.length) seen = new JsSet(set.map(valueId));
      if (seen.has(valueId(v))) return true;
      // 有 equals 的物件（BigInteger）要一個個比。
      return v != null && typeof v === 'object' && typeof v.equals === 'function' && set.indexOf(v) >= 0;
    }
    hide(set, 'contains', has);
    hide(set, 'add', function(v) {
      if (has(v)) return false;
      set.push(v);
      seen.add(valueId(v));
      return true;
    });
    hide(set, 'remove', function(v) {
      var i = has(v) ? set.indexOf(v) : -1;
      if (i < 0) return false;
      seen.delete(valueId(set[i]));
      set.splice(i, 1);
      return true;
    });
    hide(set, 'addAll', function(more) {
      var items = typeof more.toArray === 'function' ? more.toArray() : more;
      var changed = false;
      for (var j = 0; j < items.length; j++) changed = set.add(items[j]) || changed;
      return changed;
    });
    if (init != null) set.addAll(init);
    return set;
  }
  named('HashSet', HashSet);

  var UUID = named('UUID', {
    randomUUID: function() {
      var id = String(java.randomUUID());
      return { toString: function() { return id; } };
    }
  });

  // ─── 日期 ───────────────────────────────────────────────────
  function JavaDate(ms) { this._t = ms == null ? JsDate.now() : Number(ms); }
  JavaDate.prototype.getTime = function() { return this._t; };
  JavaDate.prototype.toString = function() { return new JsDate(this._t).toString(); };
  named('Date', JavaDate);
  /// java.util.TimeZone：分鐘數的位移；認得 GMT±h[:mm]、UTC 與幾個常用地區。
  var ZONES = { 'UTC': 0, 'GMT': 0, 'Asia/Shanghai': 480, 'PRC': 480, 'Asia/Taipei': 480,
    'Asia/Hong_Kong': 480, 'Asia/Tokyo': 540, 'Asia/Seoul': 540 };
  var TimeZone = named('TimeZone', {
    getTimeZone: function(id) {
      id = String(id);
      var m = /^(?:GMT|UTC)([+-])(\d{1,2})(?::?(\d{2}))?$/.exec(id);
      var offset = m ? (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3] || 0))
        : (ZONES.hasOwnProperty(id) ? ZONES[id] : null);
      return { _offset: offset, getID: function() { return id; } };
    },
    getDefault: function() { return { _offset: null, getID: function() { return 'default'; } }; }
  });
  var WEEK_SHORT = ['週日', '週一', '週二', '週三', '週四', '週五', '週六'];
  var WEEK_LONG = ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'];
  function pad(n, w) { n = String(Math.abs(n)); while (n.length < w) n = '0' + n; return n; }
  /// java.text.SimpleDateFormat：手機語言是中文時的寫法（月份「1月」、星期
  /// 「週四」、上午／下午）；時區預設手機的，可以 setTimeZone。
  function SimpleDateFormat(pattern) {
    this._p = String(pattern || 'yyyy-MM-dd HH:mm:ss');
    this._zone = null;
  }
  SimpleDateFormat.prototype.setTimeZone = function(zone) { this._zone = zone && zone._offset != null ? zone._offset : null; };
  SimpleDateFormat.prototype._fields = function(t) {
    var offset = this._zone != null ? this._zone : -new JsDate(t).getTimezoneOffset();
    var d = new JsDate(t + offset * 60000);
    return { y: d.getUTCFullYear(), M: d.getUTCMonth() + 1, d: d.getUTCDate(), H: d.getUTCHours(),
      m: d.getUTCMinutes(), s: d.getUTCSeconds(), S: d.getUTCMilliseconds(), E: d.getUTCDay(), offset: offset };
  };
  SimpleDateFormat.prototype.format = function(date) {
    var t = date == null ? JsDate.now() : (typeof date.getTime === 'function' ? date.getTime() : Number(date));
    var f = this._fields(t);
    return this._p.replace(/'([^']*)'|y+|M+|d+|H+|h+|k+|K+|m+|s+|S+|E+|a+|Z+|X+|u+/g, function(token, literal) {
      if (literal !== undefined) return literal === '' ? "'" : literal;
      var w = token.length;
      switch (token.charAt(0)) {
        case 'y': return w === 2 ? pad(f.y % 100, 2) : pad(f.y, w);
        case 'M': return w >= 3 ? f.M + '月' : pad(f.M, w);
        case 'd': return pad(f.d, w);
        case 'H': return pad(f.H, w);
        case 'k': return pad(f.H || 24, w);
        case 'K': return pad(f.H % 12, w);
        case 'h': return pad(f.H % 12 || 12, w);
        case 'm': return pad(f.m, w);
        case 's': return pad(f.s, w);
        case 'S': return pad(f.S, w);
        case 'E': return w >= 4 ? WEEK_LONG[f.E] : WEEK_SHORT[f.E];
        case 'u': return String(f.E || 7);
        case 'a': return f.H < 12 ? '上午' : '下午';
        case 'Z': return (f.offset < 0 ? '-' : '+') + pad(Math.floor(Math.abs(f.offset) / 60), 2) + pad(Math.abs(f.offset) % 60, 2);
        case 'X':
          if (f.offset === 0) return 'Z';
          var h = (f.offset < 0 ? '-' : '+') + pad(Math.floor(Math.abs(f.offset) / 60), 2);
          return w === 1 ? h : h + (w === 3 ? ':' : '') + pad(Math.abs(f.offset) % 60, 2);
      }
      return token;
    });
  };
  /// parse：數字欄位（y M d H m s S）照格式讀回日期。
  SimpleDateFormat.prototype.parse = function(text) {
    var order = [];
    var source = this._p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/y+|M+|d+|H+|m+|s+|S+/g, function(token) {
      order.push(token.charAt(0));
      return '(\\d{1,' + Math.max(token.length, token.charAt(0) === 'y' ? 4 : 2) + '})';
    });
    var match = new RegExp('^' + source).exec(String(text));
    if (!match) throw javaError('java.text.ParseException', 'Unparseable date: "' + text + '"');
    var v = { y: 1970, M: 1, d: 1, H: 0, m: 0, s: 0, S: 0 };
    order.forEach(function(k, i) { v[k] = Number(match[i + 1]); });
    var utc = JsDate.UTC(v.y, v.M - 1, v.d, v.H, v.m, v.s, v.S);
    var offset = this._zone != null ? this._zone : -new JsDate(utc).getTimezoneOffset();
    return new JavaDate(utc - offset * 60000);
  };
  named('SimpleDateFormat', SimpleDateFormat);

  // ─── java.io 與 java.util.zip ──────────────────────────────
  function ByteArrayOutputStream() { this._bytes = []; }
  ByteArrayOutputStream.prototype.write = function(bytes, off, len) {
    if (typeof bytes === 'number') { this._bytes.push(toByte(bytes)); return; }
    var part = slice(normalizeByteArray(bytes), off, len);
    for (var i = 0; i < part.length; i++) this._bytes.push(toByte(part[i]));
  };
  ByteArrayOutputStream.prototype.toByteArray = function() { return this._bytes.slice(); };
  ByteArrayOutputStream.prototype.size = function() { return this._bytes.length; };
  ByteArrayOutputStream.prototype.reset = function() { this._bytes = []; };
  ByteArrayOutputStream.prototype.toString = function(charset) { return java.bytesToStr(this._bytes, charset || 'UTF-8'); };
  ByteArrayOutputStream.prototype.close = function() {};
  named('ByteArrayOutputStream', ByteArrayOutputStream);

  /// 讀位元組的共同做法：read() 傳回 0～255、讀完是 -1；read(buf[, off, len])
  /// 讀進 buf、傳回讀了幾個。
  function readerOf(Type) {
    Type.prototype.read = function(buffer, off, len) {
      var end = this._end;
      if (buffer === undefined) return this._pos < end ? toByte(this._bytes[this._pos++]) : -1;
      var start = off == null ? 0 : off;
      var want = len == null ? buffer.length - start : len;
      if (start < 0 || want < 0 || start + want > buffer.length) throw javaError('java.lang.IndexOutOfBoundsException');
      if (want === 0) return 0;
      if (this._pos >= end) return -1;
      var count = Math.min(want, end - this._pos);
      for (var i = 0; i < count; i++) buffer[start + i] = this._bytes[this._pos++];
      return count;
    };
    Type.prototype.available = function() { return this._end - this._pos; };
    Type.prototype.close = function() {};
    return Type;
  }
  /// (陣列[, 起點, 長度])：只讀那一段，同 Java。
  function ByteArrayInputStream(bytes, off, len) {
    this._bytes = normalizeByteArray(bytes);
    this._pos = off || 0;
    this._end = len == null ? this._bytes.length : Math.min(this._bytes.length, this._pos + len);
  }
  readerOf(named('ByteArrayInputStream', ByteArrayInputStream));
  /// java.io.File(路徑) 或 (上層, 名稱)：只能碰書源的檔案資料夾
  /// （`java.getFile` 給的就是那裡面的）。
  function JavaFile(parent, child) {
    var base = parent instanceof JavaFile ? parent._path : String(parent);
    this._path = child === undefined ? base : base.replace(/[\/\\]+$/, '') + '/' + String(child);
  }
  function fileOp(op, path, arg) {
    return global.__lrWait('_fileOp', [op, path, arg === undefined ? null : arg]);
  }
  JavaFile.prototype.getPath = function() { return this._path; };
  JavaFile.prototype.getAbsolutePath = function() { return this._path; };
  JavaFile.prototype.getCanonicalPath = function() { return fileOp('canonical', this._path); };
  JavaFile.prototype.toString = function() { return this._path; };
  JavaFile.prototype.getName = function() { return this._path.replace(/[\/\\]+$/, '').split(/[\/\\]/).pop(); };
  JavaFile.prototype.getParent = function() {
    var i = Math.max(this._path.lastIndexOf('/'), this._path.lastIndexOf('\\'));
    return i <= 0 ? null : this._path.substring(0, i);
  };
  JavaFile.prototype.getParentFile = function() {
    var parent = this.getParent();
    return parent == null ? null : new JavaFile(parent);
  };
  ['exists', 'isFile', 'isDirectory', 'length', 'lastModified', 'delete', 'mkdirs', 'mkdir', 'createNewFile']
    .forEach(function(op) {
      JavaFile.prototype[op] = function() { return fileOp(op, this._path); };
    });
  JavaFile.prototype.list = function() { return fileOp('list', this._path); };
  JavaFile.prototype.listFiles = function() {
    var names = this.list();
    var self = this;
    return names == null ? null : names.map(function(name) { return new JavaFile(self, name); });
  };
  named('File', JavaFile);
  /// 從 InputStream 讀出還沒讀的位元組（解壓串流用）。
  function remaining(input) {
    if (input == null) return [];
    if (input._bytes !== undefined) return input._bytes.slice(input._pos || 0, input._end == null ? input._bytes.length : input._end);
    return normalizeByteArray(input);
  }
  function GZIPInputStream(input) {
    this._bytes = normalizeByteArray(send('_gunzipBytes', JSON.stringify(remaining(input))));
    this._pos = 0;
    this._end = this._bytes.length;
  }
  readerOf(named('GZIPInputStream', GZIPInputStream));
  /// java.util.zip.Inflater：setInput 後 inflate(buf) 解出位元組；nowrap 是沒有
  /// zlib 標頭的 deflate。
  function Inflater(nowrap) { this._nowrap = !!nowrap; this._out = null; this._pos = 0; }
  Inflater.prototype.setInput = function(bytes, off, len) {
    this._out = normalizeByteArray(send('_inflateBytes', JSON.stringify([slice(normalizeByteArray(bytes), off, len), this._nowrap])));
    this._pos = 0;
  };
  Inflater.prototype.inflate = function(buffer, off, len) {
    if (!this._out) return 0;
    var start = off || 0, want = len == null ? buffer.length - start : len;
    var count = Math.min(want, this._out.length - this._pos);
    for (var i = 0; i < count; i++) buffer[start + i] = this._out[this._pos++];
    return count;
  };
  Inflater.prototype.finished = function() { return !!this._out && this._pos >= this._out.length; };
  Inflater.prototype.needsInput = function() { return !this._out; };
  Inflater.prototype.getRemaining = function() { return 0; };
  Inflater.prototype.end = function() {};
  Inflater.prototype.reset = function() { this._out = null; this._pos = 0; };
  named('Inflater', Inflater);
  function InflaterInputStream(input, inflater) {
    this._bytes = normalizeByteArray(send('_inflateBytes', JSON.stringify([remaining(input), !!(inflater && inflater._nowrap)])));
    this._pos = 0;
    this._end = this._bytes.length;
  }
  readerOf(named('InflaterInputStream', InflaterInputStream));

  // ─── java.security、javax.crypto、java.nio ─────────────────
  /// update 的參數版本照 Java：一個位元組、整個陣列、陣列的一段。
  function digester(feed) {
    return function(v, off, len) {
      if (typeof v === 'number' && off === undefined) feed([toByte(v)]);
      else feed(slice(bytesOf(v), off, len));
    };
  }
  var MessageDigest = named('MessageDigest', {
    getInstance: function(algorithm) {
      var buffer = [];
      var md = {
        update: digester(function(b) { buffer = buffer.concat(b); }),
        digest: function(v, off, len) {
          if (v !== undefined) md.update(v, off, len);
          var out = normalizeByteArray(send('_digestBytes', JSON.stringify([buffer, String(algorithm)])));
          buffer = [];
          return out;
        },
        reset: function() { buffer = []; },
        getAlgorithm: function() { return String(algorithm); }
      };
      return md;
    }
  });
  var Mac = named('Mac', {
    getInstance: function(algorithm) {
      var key = null, buffer = [];
      var mac = {
        init: function(spec) {
          key = normalizeByteArray(spec && spec.bytes !== undefined ? spec.bytes : spec);
          buffer = [];
        },
        update: digester(function(b) { buffer = buffer.concat(b); }),
        doFinal: function(v, off) {
          if (key == null) throw javaError('java.lang.IllegalStateException', 'MAC not initialized');
          if (v !== undefined && typeof off !== 'number') mac.update(v);
          var out = normalizeByteArray(send('_hmacBytes', JSON.stringify([buffer, String(algorithm), key])));
          buffer = [];
          // doFinal(output, outOffset)：寫進給的陣列。
          if (v !== undefined && typeof off === 'number') {
            for (var i = 0; i < out.length; i++) v[off + i] = out[i];
            return undefined;
          }
          return out;
        },
        reset: function() { buffer = []; },
        getAlgorithm: function() { return String(algorithm); },
        getMacLength: function() { return /512/.test(algorithm) ? 64 : /384/.test(algorithm) ? 48 : /256/.test(algorithm) ? 32 : /SHA1|SHA$/i.test(algorithm) ? 20 : 16; }
      };
      return mac;
    }
  });
  function SecureRandom() {}
  SecureRandom.prototype.nextBytes = function(bytes) {
    var random = normalizeByteArray(send('_randomBytes', JSON.stringify(bytes.length)));
    for (var i = 0; i < bytes.length; i++) bytes[i] = random[i];
  };
  SecureRandom.prototype.generateSeed = function(n) {
    return normalizeByteArray(send('_randomBytes', JSON.stringify(Number(n))));
  };
  SecureRandom.prototype.nextInt = function(bound) {
    var b = normalizeByteArray(send('_randomBytes', JSON.stringify(4)));
    var v = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
    return bound == null ? (v | 0) : v % Number(bound);
  };
  named('SecureRandom', SecureRandom);

  /// java.nio.ByteBuffer：固定容量、大端序；put 有相對與絕對位置兩種，超過
  /// 容量丟 BufferOverflowException；array() 是同一個陣列。
  var ByteBuffer = named('ByteBuffer', {
    allocate: function(capacity) { return makeBuffer(new Array(capacity).fill(0)); },
    wrap: function(bytes) { return makeBuffer(normalizeByteArray(bytes)); }
  });
  function makeBuffer(bytes) {
    var pos = 0;
    function write(at, list) {
      var index = at == null ? pos : at;
      if (index < 0 || index + list.length > bytes.length) {
        throw javaError(at == null ? 'java.nio.BufferOverflowException' : 'java.lang.IndexOutOfBoundsException');
      }
      for (var j = 0; j < list.length; j++) bytes[index + j] = toByte(list[j]);
      if (at == null) pos += list.length;
    }
    function int32(v) { return [(v >>> 24) & 0xFF, (v >>> 16) & 0xFF, (v >>> 8) & 0xFF, v & 0xFF]; }
    var buf = {
      put: function(a, b, c) {
        if (typeof a === 'number' && b !== undefined && c === undefined) write(a, [b]);
        else if (typeof a === 'number') write(null, [a]);
        else write(null, slice(normalizeByteArray(a), b, c));
        return buf;
      },
      putInt: function(a, b) { if (b === undefined) write(null, int32(a)); else write(a, int32(b)); return buf; },
      putShort: function(a, b) {
        var s = function(v) { return [(v >>> 8) & 0xFF, v & 0xFF]; };
        if (b === undefined) write(null, s(a)); else write(a, s(b));
        return buf;
      },
      get: function(i) { return i === undefined ? bytes[pos++] : bytes[i]; },
      array: function() { return bytes; },
      position: function(p) { if (p === undefined) return pos; pos = p; return buf; },
      capacity: function() { return bytes.length; },
      remaining: function() { return bytes.length - pos; }
    };
    return buf;
  }

  // ─── 網址 ───────────────────────────────────────────────────
  /// java.net.URL：保存原本的網址，getQuery 是原樣（不解碼）。
  function JavaURL(a, b) {
    var spec = b === undefined ? String(a) : String(b);
    var base = b === undefined ? null : String(a);
    var parts = send('toURL', JSON.stringify([spec, base]));
    if (!parts || !parts.protocol) throw javaError('java.net.MalformedURLException', 'no protocol: ' + spec);
    this._p = parts;
  }
  JavaURL.prototype.getHost = function() { return this._p.host; };
  JavaURL.prototype.getPort = function() { return this._p.port; };
  JavaURL.prototype.getDefaultPort = function() { return this._p.protocol === 'https' ? 443 : (this._p.protocol === 'http' ? 80 : -1); };
  JavaURL.prototype.getProtocol = function() { return this._p.protocol; };
  JavaURL.prototype.getPath = function() { return this._p.pathname; };
  JavaURL.prototype.getQuery = function() { return this._p.query; };
  JavaURL.prototype.getRef = function() { return this._p.ref; };
  JavaURL.prototype.getUserInfo = function() { return this._p.userInfo || null; };
  JavaURL.prototype.getFile = function() { return this._p.pathname + (this._p.query != null ? '?' + this._p.query : ''); };
  JavaURL.prototype.getAuthority = function() {
    return (this._p.userInfo ? this._p.userInfo + '@' : '') + this._p.host + (this._p.port > 0 ? ':' + this._p.port : '');
  };
  JavaURL.prototype.toString = function() { return this._p.href; };
  JavaURL.prototype.toExternalForm = JavaURL.prototype.toString;
  named('URL', JavaURL);
  var URLEncoder = named('URLEncoder', {
    encode: function(s, enc) { return java.encodeURI(s, enc || 'UTF-8'); }
  });
  /// java.net.URLDecoder：+ 變空白，連續的 %XX 照字元集解成文字；不完整的
  /// % 丟 IllegalArgumentException，同 Java。
  var URLDecoder = named('URLDecoder', {
    decode: function(s, enc) {
      var text = String(s == null ? '' : s);
      if (/%(?![0-9a-fA-F]{2})/.test(text)) {
        throw javaError('java.lang.IllegalArgumentException', 'URLDecoder: Illegal hex characters in escape (%) pattern');
      }
      return text.replace(/\+/g, ' ').replace(/(%[0-9a-fA-F]{2})+/g, function(run) {
        var bytes = run.substring(1).split('%').map(function(h) { return parseInt(h, 16); });
        return java.bytesToStr(bytes, enc || 'UTF-8');
      });
    }
  });
  function noSocket() { throw javaError('java.lang.UnsupportedOperationException', '夜讀不支援規則 JS 直接開網路連線（java.net.Socket）'); }
  /// okhttp3.HttpUrl：只收 http／https，parse 失敗傳回 null；queryParameter
  /// 取第一個值；topPrivateDomain 照公共字尾表（`_topPrivateDomain`），網址是
  /// IP 位址或本身就是公共字尾時是 null。
  var HttpUrl = named('HttpUrl', {
    parse: function(url) {
      var u;
      try { u = new JavaURL(url); } catch (e) { return null; }
      if (u.getProtocol() !== 'http' && u.getProtocol() !== 'https') return null;
      // java.net.URL 的 IPv6 主機帶方括號，OkHttp 的 host() 不帶。
      var host = u.getHost().charAt(0) === '[' ? u.getHost().slice(1, -1) : u.getHost();
      return {
        host: function() { return host; },
        topPrivateDomain: function() { return JSON.parse(send('_topPrivateDomain', JSON.stringify(host))); },
        scheme: function() { return u.getProtocol(); },
        port: function() { return u.getPort() > 0 ? u.getPort() : u.getDefaultPort(); },
        encodedPath: function() { return u.getPath(); },
        query: function() { return u.getQuery() == null ? null : URLDecoder.decode(u.getQuery().replace(/\+/g, '%2B'), 'UTF-8'); },
        encodedQuery: function() { return u.getQuery(); },
        queryParameter: function(name) {
          var q = u.getQuery();
          if (q == null) return null;
          var pairs = q.split('&');
          for (var i = 0; i < pairs.length; i++) {
            var eq = pairs[i].indexOf('=');
            var key = eq < 0 ? pairs[i] : pairs[i].substring(0, eq);
            if (URLDecoder.decode(key, 'UTF-8') === name) return eq < 0 ? null : URLDecoder.decode(pairs[i].substring(eq + 1), 'UTF-8');
          }
          return null;
        },
        toString: function() { return u.toString(); }
      };
    }
  });
  HttpUrl.get = function(url) {
    var u = HttpUrl.parse(url);
    if (u == null) throw javaError('java.lang.IllegalArgumentException', 'Expected URL scheme http or https: ' + url);
    return u;
  };

  // ─── Base64 ────────────────────────────────────────────────
  /// android.util.Base64：flags 照 Android（DEFAULT 每 76 字換行）；
  /// (陣列, 起點, 長度, flags) 的版本只用那一段。
  function androidArgs(data, a, b, c) {
    if (c !== undefined) return { data: slice(bytesOf(data), a, b), flags: c };
    return { data: data, flags: a == null ? 0 : a };
  }
  var AndroidBase64 = named('Base64', {
    DEFAULT: 0, NO_PADDING: 1, NO_WRAP: 2, CRLF: 4, URL_SAFE: 8, NO_CLOSE: 16,
    encodeToString: function(data, a, b, c) { var x = androidArgs(data, a, b, c); return java.base64Encode(x.data, x.flags); },
    encode: function(data, a, b, c) {
      var x = androidArgs(data, a, b, c);
      return java.strToBytes(java.base64Encode(x.data, x.flags), 'US-ASCII');
    },
    decode: function(data, a, b, c) {
      var x = androidArgs(data, a, b, c);
      var text = isText(x.data) ? String(x.data) : java.bytesToStr(normalizeByteArray(x.data), 'US-ASCII');
      return java.base64DecodeToByteArray(text, x.flags) || [];
    }
  });
  /// java.util.Base64：decoder 收文字或位元組。
  function jdkDecoder(flags) {
    return {
      decode: function(value) {
        var text = isText(value) ? String(value) : java.bytesToStr(normalizeByteArray(value), 'US-ASCII');
        return java.base64DecodeToByteArray(text, flags) || [];
      }
    };
  }
  function jdkEncoder(flags) {
    return {
      encodeToString: function(data) { return java.base64Encode(data, flags); },
      encode: function(data) { return java.strToBytes(java.base64Encode(data, flags), 'US-ASCII'); },
      withoutPadding: function() { return jdkEncoder(flags | 1); }
    };
  }
  var JdkBase64 = named('Base64', {
    getDecoder: function() { return jdkDecoder(0); },
    getUrlDecoder: function() { return jdkDecoder(8); },
    getMimeDecoder: function() { return jdkDecoder(0); },
    getEncoder: function() { return jdkEncoder(2); },
    getUrlEncoder: function() { return jdkEncoder(10); }
  });

  // ─── 其他函式庫 ─────────────────────────────────────────────
  /// com.jayway.jsonpath.JsonPath。
  var JsonPath = named('JsonPath', {
    read: function(json, path) {
      var text = isText(json) ? String(json) : JSON.stringify(normalizeRuleResult(json));
      return send('_jsonPathRead', JSON.stringify([text, String(path)]));
    },
    parse: function(json) { return { read: function(path) { return JsonPath.read(json, path); } }; }
  });
  /// cn.hutool（Legado 內建）的雜湊。
  function hutoolDigest(algorithm) {
    return function(v) {
      var out = normalizeByteArray(send('_digestBytes', JSON.stringify([bytesOf(v), algorithm])));
      return out.map(function(b) { return (toByte(b) + 0x100).toString(16).substring(1); }).join('');
    };
  }
  var DigestUtil = named('DigestUtil', {
    md5Hex: hutoolDigest('MD5'), sha1Hex: hutoolDigest('SHA-1'),
    sha256Hex: hutoolDigest('SHA-256'), sha512Hex: hutoolDigest('SHA-512'),
    md5Hex16: function(v) { return hutoolDigest('MD5')(v).substring(8, 24); }
  });
  var SecureUtil = named('SecureUtil', { md5: hutoolDigest('MD5'), sha1: hutoolDigest('SHA-1'), sha256: hutoolDigest('SHA-256') });
  /// Legado 的 StrResponse(網址, 內文)：登入檢查拿它換掉抓到的回應。
  var StrResponse = named('StrResponse', function(url, body) {
    return buildHttpResponse({ url: String(url), requestUrl: String(url), body: body == null ? '' : String(body), code: 200, message: 'OK', headers: {} });
  });

  var Packages = {
    org: global.org,
    java: {
      lang: {
        String: function(value, charset) { return new JavaString(value, charset); },
        Integer: global.Integer,
        Thread: Thread,
        System: JavaSystem,
        StringBuilder: StringBuilder
      },
      io: { ByteArrayOutputStream: ByteArrayOutputStream, ByteArrayInputStream: ByteArrayInputStream, File: JavaFile },
      util: {
        Arrays: global.Arrays,
        Base64: JdkBase64,
        HashMap: HashMap,
        LinkedHashMap: LinkedHashMap,
        Properties: Properties,
        TreeMap: TreeMap,
        ArrayList: ArrayList,
        LinkedList: LinkedList,
        HashSet: HashSet,
        UUID: UUID,
        Date: JavaDate,
        TimeZone: TimeZone,
        zip: { GZIPInputStream: GZIPInputStream, Inflater: Inflater, InflaterInputStream: InflaterInputStream },
        concurrent: {
          locks: { LockSupport: LockSupport },
          atomic: atomics
        }
      },
      text: { SimpleDateFormat: SimpleDateFormat },
      math: { BigInteger: BigInteger },
      security: { MessageDigest: MessageDigest, SecureRandom: SecureRandom },
      nio: { ByteBuffer: ByteBuffer },
      net: {
        URL: JavaURL, URLEncoder: URLEncoder, URLDecoder: URLDecoder,
        Socket: noSocket, InetAddress: { getByName: noSocket }, InetSocketAddress: noSocket
      }
    },
    javax: {
      crypto: {
        Cipher: global.Cipher,
        Mac: Mac,
        spec: {
          SecretKeySpec: global.SecretKeySpec,
          IvParameterSpec: global.IvParameterSpec,
          GCMParameterSpec: global.GCMParameterSpec
        }
      }
    },
    android: { util: { Base64: AndroidBase64 } },
    com: { jayway: { jsonpath: { JsonPath: JsonPath } } },
    cn: { hutool: { crypto: { digest: { DigestUtil: DigestUtil }, SecureUtil: SecureUtil } } },
    io: { legado: { app: { help: { http: { StrResponse: StrResponse } } } } },
    okhttp3: { HttpUrl: HttpUrl }
  };
  global.Packages = Packages;
  global.android = Packages.android;
  global.javax = Packages.javax;
  global.com = Packages.com;
  global.cn = Packages.cn;
  global.okhttp3 = Packages.okhttp3;
  // 給書源 JS 外的橋接用：Legado 交給書源的 Map。
  global.__lrJavaMap = wrapMap;
})(globalThis);
''');
  }
}

/// `java.lang.System.getProperties()` 的資料：Legado 是整個 App 共用 JVM 的
/// 那一份，夜讀每次解析開新的 JS 引擎，所以放在 Dart 這邊，整個書源 isolate
/// 共用，App 關掉就沒了（同 Legado）。
///
/// 鍵照 JSON 文字存（數字 1 與文字 "1" 是兩個鍵）。值是文字、數字、true/false，
/// 或 JS 那邊包好的 `{__atomic: 格子編號, type}`、`{__object: 內容, stamp}`；
/// AtomicLong 這類的值存在 [_cells]，哪個引擎拿到都讀寫同一格。
abstract final class JavaSystemProperties {
  static final Map<String, Object?> _entries = {};
  static final Map<int, Object?> _cells = {};
  static int _nextId = 0;
  static bool _seeded = false;

  /// Android 上固定的幾項。
  static const _defaults = <String, String>{
    'java.vm.name': 'Dalvik',
    'java.vendor': 'The Android Project',
    'os.name': 'Linux',
    'file.separator': '/',
    'path.separator': ':',
    'line.separator': '\n',
    'user.dir': '/',
  };

  static Map<String, Object?> get _map {
    if (!_seeded) {
      _seeded = true;
      _defaults.forEach((k, v) => _entries[jsonEncode(k)] = v);
    }
    return _entries;
  }

  /// JS 送來的 `[運算, 參數…]`，傳回可以 JSON 編碼的結果。
  static Object? handle(List<dynamic> args) {
    final op = args[0] as String;
    String key() => jsonEncode(args[1]);
    switch (op) {
      case 'has':
        return _map.containsKey(key());
      case 'get':
        return _map[key()];
      case 'put':
        _map[key()] = args[2];
        return null;
      case 'remove':
        return _map.remove(key()) != null;
      case 'keys':
        return [for (final k in _map.keys) jsonDecode(k)];
      case 'size':
        return _map.length;
      case 'clear':
        _map.clear();
        return null;
      case 'stamp':
        return ++_nextId;
      case 'cellNew':
        _cells[++_nextId] = args[1];
        return _nextId;
      case 'cellGet':
        return _cells[args[1]];
      case 'cellSet':
        _cells[args[1] as int] = args[2];
        return null;
    }
    throw ArgumentError.value(op, 'op');
  }

  /// 測試之間清空，回到剛開 App 的樣子。
  @visibleForTesting
  static void reset() {
    _entries.clear();
    _cells.clear();
    _seeded = false;
  }
}

/// `java.math.BigInteger` 的運算：`[運算, 值, 參數…]`，值都是十進位字串。傳回
/// `{value}`，Java 會丟例外的情況傳回 `{error, message}`，由 JS 丟出同樣的錯。
Map<String, Object?> _bigIntegerOp(List<dynamic> args) {
  BigInt at(int i) => BigInt.parse(args[i].toString());
  int intAt(int i) => (args[i] as num).toInt();
  List<int> bytesAt(int i) => List<int>.from(args[i] as List);
  BigInt magnitude(List<int> bytes) =>
      bytes.fold(BigInt.zero, (v, b) => (v << 8) | BigInt.from(b & 0xFF));
  Map<String, Object?> number(BigInt v) => {'value': v.toString()};
  Map<String, Object?> fail(String type, String message) => {
    'error': type,
    'message': message,
  };
  const arithmetic = 'java.lang.ArithmeticException';
  const numberFormat = 'java.lang.NumberFormatException';
  final op = args[0].toString();
  try {
    switch (op) {
      case 'parse':
        // Java 不去頭尾空白；radix 不在 2–36 也是 NumberFormatException。
        final text = args[1].toString();
        final radix = intAt(2);
        if (radix < 2 || radix > 36) {
          return fail(numberFormat, 'Radix out of range');
        }
        final digits = text.startsWith('-') || text.startsWith('+')
            ? text.substring(1)
            : text;
        final parsed = RegExp(r'^[0-9a-zA-Z]+$').hasMatch(digits)
            ? BigInt.tryParse(text, radix: radix)
            : null;
        if (parsed == null) {
          return fail(numberFormat, 'For input string: "$text"');
        }
        return number(parsed);
      case 'bytes':
        final bytes = bytesAt(1);
        if (bytes.isEmpty) return fail(numberFormat, 'Zero length BigInteger');
        var v = magnitude(bytes);
        if (bytes.first & 0x80 != 0) {
          v -= BigInt.one << (bytes.length * 8);
        }
        return number(v);
      case 'magnitude':
        final signum = intAt(1);
        final v = magnitude(bytesAt(2));
        if (signum < -1 || signum > 1) {
          return fail(numberFormat, 'Invalid signum value');
        }
        if (signum == 0 && v != BigInt.zero) {
          return fail(numberFormat, 'signum-magnitude mismatch');
        }
        return number(signum < 0 ? -v : v);
      case 'random':
        if (intAt(2) < 0) {
          return fail(
            'java.lang.IllegalArgumentException',
            'numBits must be non-negative',
          );
        }
        return number(
          magnitude(bytesAt(1)) & ((BigInt.one << intAt(2)) - BigInt.one),
        );
      case 'add':
        return number(at(1) + at(2));
      case 'subtract':
        return number(at(1) - at(2));
      case 'multiply':
        return number(at(1) * at(2));
      case 'divide':
      case 'remainder':
        if (at(2) == BigInt.zero) {
          return fail(arithmetic, 'BigInteger divide by zero');
        }
        return number(op == 'divide' ? at(1) ~/ at(2) : at(1).remainder(at(2)));
      case 'mod':
        if (at(2) <= BigInt.zero) {
          return fail(arithmetic, 'BigInteger: modulus not positive');
        }
        return number(at(1) % at(2));
      case 'modPow':
        final mod = at(3);
        if (mod <= BigInt.zero) {
          return fail(arithmetic, 'BigInteger: modulus not positive');
        }
        final exp = at(2);
        final base = exp.isNegative ? at(1).modInverse(mod) : at(1) % mod;
        // Dart 的 modPow 在指數 0、模數 1 時是 1，Java 是 0：結果再取一次模。
        return number(base.modPow(exp.abs(), mod) % mod);
      case 'modInverse':
        if (at(2) <= BigInt.zero) {
          return fail(arithmetic, 'BigInteger: modulus not positive');
        }
        return number(at(1).modInverse(at(2)));
      case 'pow':
        if (intAt(2) < 0) return fail(arithmetic, 'Negative exponent');
        return number(at(1).pow(intAt(2)));
      case 'negate':
        return number(-at(1));
      case 'abs':
        return number(at(1).abs());
      case 'not':
        return number(~at(1));
      case 'and':
        return number(at(1) & at(2));
      case 'or':
        return number(at(1) | at(2));
      case 'xor':
        return number(at(1) ^ at(2));
      case 'andNot':
        return number(at(1) & ~at(2));
      case 'min':
        return number(at(1) <= at(2) ? at(1) : at(2));
      case 'max':
        return number(at(1) >= at(2) ? at(1) : at(2));
      case 'shiftLeft':
        final n = intAt(2);
        return number(n >= 0 ? at(1) << n : at(1) >> -n);
      case 'shiftRight':
        final n = intAt(2);
        return number(n >= 0 ? at(1) >> n : at(1) << -n);
      case 'setBit':
      case 'clearBit':
      case 'flipBit':
      case 'testBit':
        final n = intAt(2);
        if (n < 0) return fail(arithmetic, 'Negative bit address');
        final bit = BigInt.one << n;
        return switch (op) {
          'setBit' => number(at(1) | bit),
          'clearBit' => number(at(1) & ~bit),
          'flipBit' => number(at(1) ^ bit),
          _ => {'value': at(1) & bit != BigInt.zero},
        };
      case 'bitLength':
        return {'value': at(1).bitLength};
      case 'bitCount':
        // Java：負數算 ~x 的 1。
        final v = at(1).isNegative ? ~at(1) : at(1);
        return {'value': v.toRadixString(2).replaceAll('0', '').length};
      case 'compare':
        return {'value': at(1).compareTo(at(2)).sign};
      case 'intValue':
        return {'value': at(1).toSigned(32).toInt()};
      case 'longValue':
        return {'value': at(1).toSigned(64).toInt()};
      case 'toString':
        // Java：radix 不在 2–36 時照十進位。
        final radix = intAt(2);
        return {
          'value': at(1).toRadixString(radix < 2 || radix > 36 ? 10 : radix),
        };
      case 'hashCode':
        // JDK BigInteger.hashCode：大小（magnitude）的每個 32 位元字組從高到
        // 低 hash = 31 * hash + word，最後乘上正負號，都照 Java int 溢位。
        final v = at(1);
        var hash = 0;
        var mag = v.abs();
        final words = <int>[];
        while (mag > BigInt.zero) {
          words.insert(0, (mag & BigInt.from(0xFFFFFFFF)).toInt());
          mag >>= 32;
        }
        for (final word in words) {
          hash = (31 * hash + word).toSigned(32);
        }
        return {'value': (hash * v.sign).toSigned(32)};
      case 'toByteArray':
        final v = at(1);
        final length = v.bitLength ~/ 8 + 1;
        final unsigned = v.toUnsigned(length * 8);
        return {
          'value': [
            for (var i = length - 1; i >= 0; i--)
              ((unsigned >> (i * 8)) & BigInt.from(0xFF)).toInt(),
          ],
        };
    }
  } on Exception catch (error) {
    // modInverse 沒有反元素時 Dart 丟 Exception，Java 丟 ArithmeticException。
    return fail(arithmetic, error.toString());
  } on ArgumentError catch (error) {
    // 前面沒擋到的參數錯誤（例如位移量太大）不漏成 Dart 的錯誤。
    return fail(arithmetic, error.toString());
  }
  return fail('java.lang.UnsupportedOperationException', op);
}
