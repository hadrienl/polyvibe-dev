import CompanionCore
import Testing

@Test("Nothing is pruned before the Mac opened to sent its list, nor against another Mac")
func listOwnerFirstList() {
  var owner = RemoteListOwner()
  #expect(!owner.canPrune(for: "A"))
  owner.opened("A")
  #expect(!owner.canPrune(for: "A"))
  owner.listed()
  #expect(owner.canPrune(for: "A"))
  #expect(!owner.canPrune(for: "B"))
  #expect(!owner.canPrune(for: nil))
}

@Test("Opened to another Mac, the list kept is the first one's until the second sends its own")
func listOwnerOtherMac() {
  var owner = RemoteListOwner()
  owner.opened("A")
  owner.listed()
  owner.opened("B")
  #expect(!owner.canPrune(for: "A"))
  #expect(!owner.canPrune(for: "B"))
  owner.listed()
  #expect(owner.canPrune(for: "B"))
  #expect(!owner.canPrune(for: "A"))
}

@Test("Back to the first Mac before the second sent its list, nothing is pruned until it sends one")
func listOwnerBackBeforeList() {
  var owner = RemoteListOwner()
  owner.opened("A")
  owner.listed()
  owner.opened("B")
  owner.opened("A")
  #expect(!owner.canPrune(for: "A"))
  owner.listed()
  #expect(owner.canPrune(for: "A"))
}

@Test("A reconnection to the same Mac keeps its list as its own")
func listOwnerReconnection() {
  var owner = RemoteListOwner()
  owner.opened("A")
  owner.listed()
  owner.opened("A")
  #expect(owner.canPrune(for: "A"))
}

@Test("A Mac forgotten has no list left to prune against, until it sends one again")
func listOwnerForgotten() {
  var owner = RemoteListOwner()
  owner.opened("A")
  owner.listed()
  owner.forgotten()
  #expect(!owner.canPrune(for: "A"))
  owner.opened("A")
  #expect(!owner.canPrune(for: "A"))
  owner.listed()
  #expect(owner.canPrune(for: "A"))
}
