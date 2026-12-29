// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Entry in the bounded LRU `StmtCache`.
priv struct CacheEntry[V] {
  key : String
  val : V
}

///|
/// Connection-level bounded LRU prepared statement cache.
///
/// Tracks hits, misses, and evictions, and returns evicted handles from `put`
/// so drivers can immediately release server-side plans (`DEALLOCATE`,
/// `COM_STMT_CLOSE`, or `sp_unprepare`).
struct StmtCache[V] {
  cap : Int32
  entries : Array[CacheEntry[V]]
  index : Map[String, Int32]
  mut hit_count : Int64
  mut miss_count : Int64
  mut evict_count : Int64
}

///|
/// Create a bounded statement cache with `capacity` (`<= 0` disables caching).
pub fn[V] StmtCache::new(capacity~ : Int32 = 64) -> StmtCache[V] {
  let cap = if capacity < 0 { 0 } else { capacity }
  {
    cap,
    entries: [],
    index: Map([]),
    hit_count: 0L,
    miss_count: 0L,
    evict_count: 0L,
  }
}

///|
pub fn[V] StmtCache::capacity(self : StmtCache[V]) -> Int32 {
  self.cap
}

///|
pub fn[V] StmtCache::len(self : StmtCache[V]) -> Int32 {
  self.entries.length()
}

///|
pub fn[V] StmtCache::is_empty(self : StmtCache[V]) -> Bool {
  self.entries.is_empty()
}

///|
pub fn[V] StmtCache::hits(self : StmtCache[V]) -> Int64 {
  self.hit_count
}

///|
pub fn[V] StmtCache::misses(self : StmtCache[V]) -> Int64 {
  self.miss_count
}

///|
pub fn[V] StmtCache::evictions(self : StmtCache[V]) -> Int64 {
  self.evict_count
}

///|
pub fn[V] StmtCache::hit_rate(self : StmtCache[V]) -> Double {
  let total = self.hit_count + self.miss_count
  if total == 0L {
    0.0
  } else {
    self.hit_count.to_double() / total.to_double()
  }
}

///|
fn[V] StmtCache::reindex(self : StmtCache[V], from : Int32) -> Unit {
  for i in from..<self.entries.length() {
    self.index.set(self.entries[i].key, i)
  }
}

///|
/// Look up a cached statement by SQL text and promote it to most-recently-used.
pub fn[V] StmtCache::get(self : StmtCache[V], sql : String) -> V? {
  match self.index.get(sql) {
    None => {
      self.miss_count += 1L
      None
    }
    Some(idx) => {
      self.hit_count += 1L
      let entry = self.entries[idx]
      let last = self.entries.length() - 1
      if idx < last {
        self.entries.remove(idx) |> ignore
        self.entries.push(entry)
        self.reindex(idx)
      }
      Some(entry.val)
    }
  }
}

///|
/// Insert or replace a cached statement. Returns any evicted or replaced
/// handle so the caller can close it on the server.
pub fn[V] StmtCache::put(self : StmtCache[V], sql : String, val : V) -> V? {
  if self.cap == 0 {
    return Some(val)
  }
  match self.index.get(sql) {
    Some(idx) => {
      let old = self.entries[idx].val
      self.entries.remove(idx) |> ignore
      self.entries.push({ key: sql, val, })
      self.reindex(idx)
      Some(old)
    }
    None => {
      let evicted : V? = if self.entries.length() >= self.cap {
        let oldest = self.entries.remove(0)
        self.index.remove(oldest.key)
        self.evict_count += 1L
        self.reindex(0)
        Some(oldest.val)
      } else {
        None
      }
      let pos = self.entries.length()
      self.entries.push({ key: sql, val, })
      self.index.set(sql, pos)
      evicted
    }
  }
}

///|
/// Remove a single cached entry (for example after schema change / `0A000`).
pub fn[V] StmtCache::invalidate(self : StmtCache[V], sql : String) -> V? {
  match self.index.get(sql) {
    None => None
    Some(idx) => {
      let removed = self.entries.remove(idx)
      self.index.remove(sql)
      self.reindex(idx)
      Some(removed.val)
    }
  }
}

///|
/// Remove and return all cached handles so the caller can close them.
pub fn[V] StmtCache::clear(self : StmtCache[V]) -> Array[V] {
  let out : Array[V] = []
  for entry in self.entries {
    out.push(entry.val)
  }
  self.entries.clear()
  self.index.clear()
  out
}
