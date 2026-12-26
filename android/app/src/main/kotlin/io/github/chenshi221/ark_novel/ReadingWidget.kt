package io.github.chenshi221.ark_novel

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

// 桌面小组件「继续阅读」：最近读的 4 本封面，颜色跟着 App 的配色。数据由 App 写进 SharedPreferences（见 lib/next/reading_widget.dart）
class ReadingWidget : AppWidgetProvider() {
    companion object {
        const val PREFS_NAME = "HomeWidgetPreferences"
        private val renderer = Executors.newSingleThreadExecutor()
        private val latest = AtomicLong()
    }

    private val covers = intArrayOf(R.id.widget_cover0, R.id.widget_cover1, R.id.widget_cover2, R.id.widget_cover3)

    // 解码、裁切封面放到后台线程：onUpdate 在主线程上跑，图大、设备慢时会拖慢桌面，超过 10 秒还会 ANR
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        val pending = try {
            goAsync()
        } catch (e: Exception) {
            null
        }
        val app = context.applicationContext
        val request = latest.incrementAndGet()
        renderer.execute {
            try {
                if (request != latest.get()) return@execute
                // 被合并的系统广播可能只针对一个新组件，最后一次统一刷新所有仍在桌面上的实例。
                val ids = appWidgetManager.getAppWidgetIds(ComponentName(app, ReadingWidget::class.java))
                if (ids.isEmpty()) return@execute
                val snapshot = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).all
                render(app, appWidgetManager, ids, snapshot, request)
            } catch (e: Exception) {
                // 数据格式不对（例如旧版本留下的）：这次不更新，不能让 App 进程崩溃
            } finally {
                pending?.finish()
            }
        }
    }

    private fun render(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: Map<String, *>, request: Long) {
        val parsed = try {
            JSONArray(widgetData["books"] as? String ?: "[]")
        } catch (e: Exception) {
            JSONArray()
        }
        // 格式不对的条目跳过
        val books = (0 until parsed.length()).mapNotNull { parsed.optJSONObject(it) }.take(covers.size)
        val bitmaps = books.map { b ->
            if (request != latest.get()) return
            b.optString("cover").takeIf { it.isNotEmpty() }?.let { roundedCover(it, b.optJSONArray("crop")) }
        }
        val icon = (widgetData["icon"] as? String)?.let { BitmapFactory.decodeFile(it) }
        for (id in appWidgetIds) {
            if (request != latest.get()) return
            val views = RemoteViews(context.packageName, R.layout.reading_widget)
            applyColors(context, views, widgetData)
            if (icon != null) {
                views.setImageViewBitmap(R.id.widget_icon, icon)
                views.setViewVisibility(R.id.widget_icon, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_icon, View.GONE)
            }
            views.setViewVisibility(R.id.widget_empty, if (bitmaps.isEmpty()) View.VISIBLE else View.GONE)
            views.setOnClickPendingIntent(android.R.id.background, launch(context, "ark://shelf"))
            covers.forEachIndexed { i, coverId ->
                if (i >= bitmaps.size) {
                    // 不够 4 本：占着位置但不显示，封面大小不变
                    views.setViewVisibility(coverId, View.INVISIBLE)
                    return@forEachIndexed
                }
                val b = books[i]
                views.setViewVisibility(coverId, View.VISIBLE)
                val bmp = bitmaps[i]
                if (bmp != null) views.setImageViewBitmap(coverId, bmp) else views.setImageViewResource(coverId, R.mipmap.launcher_icon)
                val aid = b.optString("aid")
                val cid = b.optString("cid")
                views.setOnClickPendingIntent(coverId, launch(context, if (aid.isEmpty() || cid.isEmpty()) "ark://shelf" else "ark://reader/$aid/$cid"))
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }

    // App 跟随系统时把浅色、深色两套都给出来：安卓 12 起小组件自己随深浅色切换，不用等 App 刷新
    private fun applyColors(context: Context, views: RemoteViews, data: Map<String, *>) {
        val bgLight = parse(data["bgLight"] as? String) ?: return
        val bgDark = parse(data["bgDark"] as? String) ?: bgLight
        val accentLight = parse(data["accentLight"] as? String) ?: bgLight
        val accentDark = parse(data["accentDark"] as? String) ?: accentLight
        val subLight = parse(data["subLight"] as? String) ?: accentLight
        val subDark = parse(data["subDark"] as? String) ?: accentDark
        val mode = data["mode"] as? String ?: "system"
        val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        fun set(viewId: Int, method: String, light: Int, dark: Int) = when {
            mode == "light" -> views.setInt(viewId, method, light)
            mode == "dark" -> views.setInt(viewId, method, dark)
            Build.VERSION.SDK_INT >= 31 -> views.setColorInt(viewId, method, light, dark)
            else -> views.setInt(viewId, method, if (night) dark else light)
        }
        set(R.id.widget_bg, "setColorFilter", bgLight, bgDark)
        set(R.id.widget_title, "setTextColor", accentLight, accentDark)
        set(R.id.widget_empty, "setTextColor", subLight, subDark)
    }

    private fun parse(s: String?) = try {
        s?.let { Color.parseColor(it) }
    } catch (e: Exception) {
        null
    }

    private fun launch(context: Context, uri: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse(uri)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        return PendingIntent.getActivity(context, uri.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    // 小组件的图片走进程间传输，有大小上限：按高约 300 像素缩，再切圆角。[crop] 是书架上自选封面的裁剪框（左、上、宽、高，0~1 的比例）
    private fun roundedCover(path: String, crop: JSONArray?): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        var sample = 1
        while (bounds.outHeight / (sample * 2) >= 300) sample *= 2
        BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })?.let { full ->
            val raw = if (crop != null && crop.length() == 4) {
                val x = (crop.getDouble(0) * full.width).toInt().coerceIn(0, full.width - 1)
                val y = (crop.getDouble(1) * full.height).toInt().coerceIn(0, full.height - 1)
                val cw = (crop.getDouble(2) * full.width).toInt().coerceIn(1, full.width - x)
                val ch = (crop.getDouble(3) * full.height).toInt().coerceIn(1, full.height - y)
                Bitmap.createBitmap(full, x, y, cw, ch)
            } else full
            // 有的卷封面是横着的跨页图：从中间裁成竖版书封的比例，4 本才对得齐
            val w = minOf(raw.width, (raw.height * 0.7f).toInt())
            val src = if (w < raw.width) Bitmap.createBitmap(raw, (raw.width - w) / 2, 0, w, raw.height) else raw
            val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP) }
            val rect = RectF(0f, 0f, src.width.toFloat(), src.height.toFloat())
            val r = rect.width() * 0.045f
            val canvas = Canvas(out)
            canvas.drawRoundRect(rect, r, r, paint)
            // 与 Flutter 小封面一致，最左侧 9% 为装订折痕，右侧留一条暖白纸边。只画到小组件的输出位图上。
            paint.shader = LinearGradient(
                0f, 0f, rect.width(), 0f,
                intArrayOf(0x53000000, 0x24FFFFFF, 0, 0x2A000000, 0x29FFFFFF, 0, 0, 0xBCFFF8E9.toInt(), 0xBCFFF8E9.toInt()),
                floatArrayOf(0f, 0.017f, 0.038f, 0.050f, 0.059f, 0.09f, 0.97f, 0.973f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRoundRect(rect, r, r, paint)
            // 中间几张已经画进 out 了，马上释放（createBitmap 尺寸不变时会返回同一个对象，别重复释放）
            if (src !== raw) src.recycle()
            if (raw !== full) raw.recycle()
            full.recycle()
            out
        }
    } catch (e: Exception) {
        null
    }
}
