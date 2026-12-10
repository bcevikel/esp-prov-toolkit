package com.margelo.nitro.espprovtoolkit

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PatternMatcher
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import kotlinx.coroutines.delay

/**
 * Joins the device's open access point by name prefix (one system dialog for any matching
 * network) and holds that network until [leave]. While held, the whole process is bound to it,
 * so the SDK's HTTP transport (which uses the process default network) talks to the device.
 * It reports what Android answered and decides nothing: no retries, no timeouts.
 */
@SuppressLint("MissingPermission")
object PrefixJoin {
  private const val TAG = "PrefixJoin"
  private val mainHandler = Handler(Looper.getMainLooper())
  private val lock = Any()
  // After a leave, the longest wait for Android to drop the network, and how often to look.
  private const val LEAVE_WAIT_MS = 3000L
  private const val LEAVE_CHECK_MS = 200L

  // Guarded by lock. callback is non-null from the request until leave, unavailable or lost.
  private var callback: ConnectivityManager.NetworkCallback? = null
  private var heldNetwork: Network? = null
  private var pending: ((PTJoinCallResult) -> Unit)? = null

  private fun connectivity(ctx: Context) =
    ctx.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

  private fun wifi(ctx: Context) =
    ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

  private fun answer(status: PTJoinStatus, name: String? = null) =
    PTJoinCallResult(true, PTJoinResult(status, name, null), null)

  // Android reports quoted names, and "<unknown ssid>" when it won't say (no location permission).
  private fun cleanSsid(raw: String?): String? {
    if (raw == null || raw == WifiManager.UNKNOWN_SSID) return null
    return raw.removeSurrounding("\"")
  }

  private fun ssidFromConnectionInfo(ctx: Context): String? =
    runCatching { cleanSsid(wifi(ctx).connectionInfo?.ssid) }.getOrNull()

  fun isSupported(ctx: Context): Boolean {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
    // Phones that keep their internet Wi-Fi beside a local-only one would let the SDK's own
    // Wi-Fi callback rebind the process to the internet Wi-Fi; single-radio phones only.
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
      wifi(ctx).isStaConcurrencyForLocalOnlyConnectionsSupported) {
      return false
    }
    return true
  }

  /**
   * Starts a join; done gets Android's answer later. Called on the calling thread, not on a
   * thread pool, so a join and a leave take effect in the order JS called them.
   */
  fun start(ctx: Context, prefix: String, done: (PTJoinCallResult) -> Unit) {
    // Refuse here too, instead of relying on the caller to check isSupported() first.
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || !isSupported(ctx)) {
      // A new join ends the previous one, also when this one is refused.
      leave(ctx, prefix)
      Log.d(TAG, "join refused: not supported (API ${Build.VERSION.SDK_INT})")
      done(PTJoinCallResult(false, null, PTExtendedError.JOIN_NOT_SUPPORTED.toDouble()))
      return
    }
    val cm = connectivity(ctx)
    val cb = makeCallback(ctx)
    // A new join ends the previous one; a pending one resolves LEFT. The swap is one step:
    // joins run on a thread pool, and two at once would otherwise both find nothing to end,
    // and the second would drop the first without settling or unregistering it.
    val oldCb: ConnectivityManager.NetworkCallback?
    val oldNet: Network?
    val oldPending: ((PTJoinCallResult) -> Unit)?
    synchronized(lock) {
      oldCb = callback
      oldNet = heldNetwork
      oldPending = pending
      callback = cb
      pending = done
      heldNetwork = null
    }
    release(cm, oldCb, oldNet, oldPending, prefix)
    Log.d(TAG, "join prefix=$prefix sdk=${Build.VERSION.SDK_INT}: requestNetwork")
    try {
      val specifier = WifiNetworkSpecifier.Builder()
        .setSsidPattern(PatternMatcher(prefix, PatternMatcher.PATTERN_PREFIX))
        .build()
      // The device's network has no internet; without removing INTERNET it would never match.
      val request = NetworkRequest.Builder()
        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .setNetworkSpecifier(specifier)
        .build()
      cm.requestNetwork(request, cb, mainHandler)
      // A leave or a new join can land between the swap above and this request: it found
      // nothing registered to withdraw. Withdraw it now, or Android would keep the request,
      // and the phone on the device's network, until the app dies.
      if (synchronized(lock) { callback !== cb }) {
        Log.d(TAG, "join ended before its request was registered: withdrawing it")
        runCatching { cm.unregisterNetworkCallback(cb) }
      }
    } catch (e: Exception) {
      // The system refused the request itself (e.g. too many requests, missing permission).
      Log.e(TAG, "requestNetwork threw: $e")
      val p = synchronized(lock) {
        if (callback === cb) {
          callback = null
          val p = pending
          pending = null
          p
        } else null
      }
      runCatching { cm.unregisterNetworkCallback(cb) }
      val error = if (e is SecurityException) PTExtendedError.ESP_INSUFFICIENT_PERMISSIONS
        else PTExtendedError.JOIN_FAILED
      p?.invoke(PTJoinCallResult(false, null, error.toDouble()))
    }
  }

  private fun makeCallback(ctx: Context): ConnectivityManager.NetworkCallback =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      // Without this flag Android 12+ hides the network name in onCapabilitiesChanged.
      JoinCallback(ctx, ConnectivityManager.NetworkCallback.FLAG_INCLUDE_LOCATION_INFO)
    } else {
      JoinCallback(ctx)
    }

  private class JoinCallback : ConnectivityManager.NetworkCallback {
    private val ctx: Context

    constructor(ctx: Context) : super() {
      this.ctx = ctx
    }

    @RequiresApi(Build.VERSION_CODES.S)
    constructor(ctx: Context, flags: Int) : super(flags) {
      this.ctx = ctx
    }

    override fun onAvailable(network: Network) = onJoinAvailable(ctx, this, network)

    override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
      onJoinCapabilities(ctx, this, caps)

    override fun onUnavailable() = onJoinUnavailable(ctx, this)

    override fun onLost(network: Network) = onJoinLost(ctx, this, network)
  }

  private fun onJoinAvailable(ctx: Context, cb: ConnectivityManager.NetworkCallback, network: Network) {
    val current = synchronized(lock) {
      if (callback === cb) {
        heldNetwork = network
        true
      } else false
    }
    if (!current) return
    val bound = bindWhileHeld(connectivity(ctx), network)
    Log.d(TAG, "onAvailable $network bound=$bound")
    // Before Android 12 the name isn't in the capabilities; read it from the connection now.
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
      resolveJoined(cb, ssidFromConnectionInfo(ctx))
    }
    // On 12+ onCapabilitiesChanged follows straight away with the name.
  }

  private fun onJoinCapabilities(ctx: Context, cb: ConnectivityManager.NetworkCallback, caps: NetworkCapabilities) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
    if (synchronized(lock) { callback !== cb }) return
    val ssid = cleanSsid((caps.transportInfo as? WifiInfo)?.ssid) ?: ssidFromConnectionInfo(ctx)
    resolveJoined(cb, ssid)
  }

  private fun resolveJoined(cb: ConnectivityManager.NetworkCallback, ssid: String?) {
    val p = synchronized(lock) {
      if (callback !== cb) return
      val p = pending
      pending = null
      p
    } ?: return
    // The name can be missing when Android won't say; the caller decides what that means.
    Log.d(TAG, "joined ssid=$ssid")
    p(answer(PTJoinStatus.JOINED, ssid))
  }

  private fun onJoinUnavailable(ctx: Context, cb: ConnectivityManager.NetworkCallback) {
    val p = synchronized(lock) {
      if (callback !== cb) return
      callback = null
      heldNetwork = null
      val p = pending
      pending = null
      p
    }
    // The user cancelled, nothing matched, or the app was not in the foreground.
    Log.d(TAG, "onUnavailable")
    runCatching { connectivity(ctx).unregisterNetworkCallback(cb) }
    p?.invoke(answer(PTJoinStatus.UNAVAILABLE))
  }

  private fun onJoinLost(ctx: Context, cb: ConnectivityManager.NetworkCallback, network: Network) {
    val p = synchronized(lock) {
      if (callback !== cb) return
      callback = null
      heldNetwork = null
      val p = pending
      pending = null
      p
    }
    val cm = connectivity(ctx)
    val wasBound = cm.boundNetworkForProcess == network
    if (wasBound) cm.bindProcessToNetwork(null)
    Log.d(TAG, "onLost $network unbound=$wasBound")
    runCatching { cm.unregisterNetworkCallback(cb) }
    // Lost before it was reported joined: to the caller that is the same as unavailable.
    p?.invoke(answer(PTJoinStatus.UNAVAILABLE))
  }

  /**
   * Binds the process again to a network joined by prefix. The SDK's disconnectDevice() unbinds
   * the whole process, while the join still holds the network: without this the next connect
   * would talk over the home network and fail.
   */
  fun rebind(ctx: Context) {
    val net = synchronized(lock) { heldNetwork } ?: return
    val cm = connectivity(ctx)
    if (cm.boundNetworkForProcess == net) return
    val bound = bindWhileHeld(cm, net)
    Log.d(TAG, "rebind $net bound=$bound")
  }

  /**
   * Binds the process to a held network. The bind runs outside the lock, so a leave can land
   * between the check and the bind and find nothing bound to undo; check again after binding
   * and undo it then. Otherwise all the app's traffic would go to a network that is gone.
   */
  private fun bindWhileHeld(cm: ConnectivityManager, network: Network): Boolean {
    val bound = cm.bindProcessToNetwork(network)
    val stillHeld = synchronized(lock) { heldNetwork == network }
    if (!stillHeld && cm.boundNetworkForProcess == network) {
      cm.bindProcessToNetwork(null)
      return false
    }
    return bound
  }

  /**
   * Withdraws the request and unbinds. A pending join resolves LEFT. Safe with nothing joined.
   * Returns the network it held, if any: Android drops it a moment later (see [waitUntilGone]).
   */
  fun leave(ctx: Context?, prefix: String): Network? {
    val cb: ConnectivityManager.NetworkCallback?
    val net: Network?
    val p: ((PTJoinCallResult) -> Unit)?
    synchronized(lock) {
      cb = callback
      net = heldNetwork
      p = pending
      callback = null
      heldNetwork = null
      pending = null
    }
    release(ctx?.let { connectivity(it) }, cb, net, p, prefix)
    return net
  }

  /**
   * Waits until Android has dropped a network the join held, at most [LEAVE_WAIT_MS]. Withdrawing
   * the request only asks Android to drop it: a reading of the Wi-Fi name right after a leave
   * could still see the device's network, and a new walk-through would then skip its join and
   * connect over a network that is about to go.
   */
  suspend fun waitUntilGone(ctx: Context, network: Network) {
    val cm = connectivity(ctx)
    val started = SystemClock.elapsedRealtime()
    while (cm.getNetworkCapabilities(network) != null) {
      val waited = SystemClock.elapsedRealtime() - started
      if (waited >= LEAVE_WAIT_MS) {
        Log.d(TAG, "leave: $network still up after $waited ms, answering anyway")
        return
      }
      delay(LEAVE_CHECK_MS)
    }
    Log.d(TAG, "leave: $network gone after ${SystemClock.elapsedRealtime() - started} ms")
  }

  /** Ends a join already taken out of the state: unbinds, unregisters, resolves it LEFT. */
  private fun release(
    cm: ConnectivityManager?,
    cb: ConnectivityManager.NetworkCallback?,
    net: Network?,
    p: ((PTJoinCallResult) -> Unit)?,
    prefix: String
  ) {
    if (cb == null && p == null) return
    Log.d(TAG, "leave prefix=$prefix held=$net pending=${p != null}")
    if (cm != null) {
      if (net != null && cm.boundNetworkForProcess == net) {
        cm.bindProcessToNetwork(null)
      }
      if (cb != null) {
        runCatching { cm.unregisterNetworkCallback(cb) }
          .onFailure { Log.w(TAG, "leave: unregister failed: $it") }
      }
    }
    p?.invoke(answer(PTJoinStatus.LEFT))
  }
}
