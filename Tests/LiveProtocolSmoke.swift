// SPDX-License-Identifier: GPL-3.0-only
import Foundation
// Opt-in anonymous read-only catalogue probe. It does not download media or use an account.
@main struct LiveProtocolSmoke {
 static func main() async throws {
  let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  let api=DramaAPI(resourceDirectory:root.appendingPathComponent("Sources/Networking"))
  do {
   let first=try await api.home(feed:"latest",offset:0), next=try await api.home(feed:"latest",offset:first.nextOffset)
   print("latest_pages",first.dramas.count,next.dramas.count,"overlap",Set(first.dramas.map(\.id)).intersection(next.dramas.map(\.id)).count,"cursor_advances",next.nextOffset>first.nextOffset)
   if let drama = first.dramas.first {
    do {
     let detail = try await api.detail(drama: drama)
     let episodes = detail.episodes
     let ordered = episodes.enumerated().allSatisfy { $0.element.index == $0.offset + 1 }
     print("detail_total", detail.drama.episodeCount, "episodes", episodes.count,
           "unique_ids", Set(episodes.map(\.id)).count, "continuous", ordered, "has_summary", !detail.drama.summary.isEmpty)
    } catch { print("detail_error", error.localizedDescription) }
   }
  }catch{print("latest_error",error.localizedDescription)}
  for genre in ["comic_series","ai_series"] {
   do { let page=try await api.browse(genre:genre,filters:[:],offset:0); print(genre,"count",page.dramas.count,"cursor_advanced",page.nextOffset>0) }
   catch{print(genre,"error",error.localizedDescription)}
  }
  do { let page=try await api.home(feed:"comic",offset:0);print("comic_rank",page.dramas.count,"more",page.hasMore) }catch{print("rank_error",error.localizedDescription)}
  do {
   let first=try await api.search(query:"重生",offset:0), next=try await api.search(query:"重生",offset:first.nextOffset)
   print("search_pages",first.dramas.count,next.dramas.count,"overlap",Set(first.dramas.map(\.id)).intersection(next.dramas.map(\.id)).count)
  }catch{print("search_error",error.localizedDescription)}
  try await checkEpisodeDiscussion()
 }

 static func checkEpisodeDiscussion() async throws {
  let whitePorridge = "7703065438208412697"
  let spiritGourd = "7697574151787121726"
  let samples = [("无限白粥 第1集", whitePorridge, "7703065456646556696", true),
                 ("无限白粥 第5集", whitePorridge, "7703065456780790808", true),
                 ("无限白粥 第6集", whitePorridge, "7703065459783896088", false),
                 ("灵葫仙缘 第1集", spiritGourd, "7697626904827792409", true),
                 ("灵葫仙缘 第5集", spiritGourd, "7697626987325557785", true),
                 ("灵葫仙缘 第6集", spiritGourd, "7697626975023664153", false)]
  for (label, seriesID, episodeID, requiresComments) in samples {
   do {
    let preview = try await EpisodeDiscussionAPI.preview(seriesID: seriesID, episodeID: episodeID)
    guard !requiresComments || (preview.hasDisplayableComments && preview.totalCount != nil) else {
     throw HGError.message("\(label) 未取得预期的官网评论和计数")
    }
    print("discussion_live", label, "preview", preview.previewCount, "total", preview.totalCount.map(String.init) ?? "unknown")
   } catch EpisodeDiscussionAPI.ReadError.restrictedEpisode where !requiresComments {
    print("discussion_live", label, "restricted_episode_redirect")
   }
  }
 }
}
