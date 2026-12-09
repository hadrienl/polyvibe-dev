import CompanionCore
import Testing

@Test(
  "A swipe offers the other columns as they read from left to right, Terminé on the right (#729)",
  arguments: [
    (RemoteTaskStatus.todo, [], [RemoteTaskStatus.doing, .waiting, .done]),
    (.doing, [.todo], [.waiting, .done]),
    (.waiting, [.todo, .doing], [.done]),
    (.done, [.todo, .doing, .waiting], [.archived]),
    (.archived, [.done], []),
  ] as [(RemoteTaskStatus, [RemoteTaskStatus], [RemoteTaskStatus])])
func swipeOrder(
  status: RemoteTaskStatus, previous: [RemoteTaskStatus], next: [RemoteTaskStatus]
) {
  #expect(status.previous == previous)
  #expect(status.next == next)
}
